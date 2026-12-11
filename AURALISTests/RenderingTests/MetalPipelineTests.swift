import Testing
import Metal
import simd
@testable import AURALIS

/// Renders complete frames (particles → scene → bloom → composite) into an
/// offscreen texture and inspects the pixels. Verifies shader compilation,
/// pipeline creation, Swift ↔ Metal struct layouts, and that the scene is
/// visible, dark around the edges, animated and deterministic.
@Suite(.serialized)
struct MetalPipelineTests {
    private static let width = 160
    private static let height = 100

    // MARK: Layout guards (must match the MSL layout of ShaderTypes.h)

    @Test func frameUniformsLayoutMatchesMetal() {
        // 64 (matrix) + 64 (4 × float3) + 8 (float2) + 44 (11 scalars) = 180, padded to 16 → 192,
        // then SceneLighting: 10 float3 (160) + atmosphere float4 (16) + 3 shadow casters (48) = 224 → 416.
        #expect(MemoryLayout<SceneLighting>.stride == 224)
        #expect(MemoryLayout<FrameUniforms>.stride == 416)
        // Six float4s.
        #expect(MemoryLayout<SurfaceMaterial>.stride == 96)
        // Six float4s plus the material; the scene and particle passes upload arrays of these.
        #expect(MemoryLayout<StructureData>.stride == 192)
        #expect(MemoryLayout<FrameUniforms>.alignment == 16)
    }

    @Test func particleLayoutMatchesMetal() {
        #expect(MemoryLayout<Particle>.stride == 32)
    }

    @Test func postUniformsLayoutMatchesMetal() {
        // 8 + 6 floats (32), 4 calm-zone float4s (64), aspect + 3 padding (16).
        #expect(MemoryLayout<PostUniforms>.stride == 112)
    }

    // MARK: Pipeline

    @Test func frameRendererBuildsAllPipelines() throws {
        let renderer = try FrameRenderer(context: try RenderContext(), quality: .standard)
        #expect(renderer.particles.capacity == RenderQuality.standard.particleCount)
    }

    @Test func rendersAVisibleOrganism() throws {
        let pixels = try render(worldTime: 12)
        let center = luminance(pixels, x: Self.width / 2, y: Self.height / 2)
        // Average a 12×12 patch per corner: a single pixel may be covered by a
        // particle, which is correct behaviour, not a bright background.
        let patch = 12
        let corners = [(0, 0), (Self.width - patch, 0), (0, Self.height - patch), (Self.width - patch, Self.height - patch)]
            .map { averageLuminance(pixels, x0: $0.0, y0: $0.1, size: patch) }
        let brightest = corners.max() ?? 0
        // The organism sits at the centre of frame and is lit; corners are dark atmosphere.
        #expect(center > brightest + 10, "center \(center) should be clearly brighter than corners \(corners)")
        #expect(brightest < 30, "background corners should stay dark, got \(corners)")
    }

    @Test func outputChangesOverTime() throws {
        let early = try render(worldTime: 5)
        let later = try render(worldTime: 25)
        let changed = zip(early, later).filter { abs(Int($0) - Int($1)) > 2 }.count
        #expect(changed > early.count / 50, "only \(changed) channel values changed")
    }

    @Test func identicalStateRendersIdentically() throws {
        // Same state + freshly initialised particles must give the same image.
        #expect(try render(worldTime: 9) == render(worldTime: 9))
    }

    // MARK: Particles

    @Test func particlesStayFiniteBoundedAndMoving() throws {
        let context = try RenderContext()
        let renderer = try FrameRenderer(context: context, quality: .standard)
        let output = try makeOutputTexture(context)
        let initial = try readParticles(renderer, context)

        // 10 seconds of simulated time at 30 FPS.
        var state = EnvironmentState()
        state.seed = 3.7
        for frame in 0..<300 {
            state.worldTime = Double(frame) / 30
            state.deltaTime = frame == 0 ? 0 : 1.0 / 30
            state.camera = AutonomousCameraRig().camera(at: state.worldTime)
            let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
            try renderer.encodeFrame(into: commandBuffer, state: state, output: output)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            #expect(commandBuffer.error == nil)
        }
        let final = try readParticles(renderer, context)

        var moved = 0
        for (before, after) in zip(initial, final) {
            let position = SIMD3(after.positionLife.x, after.positionLife.y, after.positionLife.z)
            #expect(position.x.isFinite && position.y.isFinite && position.z.isFinite)
            #expect(simd_length(position) <= 6.01, "particle escaped to radius \(simd_length(position))")
            let start = SIMD3(before.positionLife.x, before.positionLife.y, before.positionLife.z)
            if simd_distance(start, position) > 0.05 { moved += 1 }
        }
        // Flow field must actually move (almost) everything.
        #expect(moved > final.count * 9 / 10, "only \(moved) of \(final.count) particles moved")
    }

    // MARK: Multiple structures (milestone 2.3)

    /// A structure in front of the anchor, right of centre, as seen by the
    /// camera at t = 0 (which sits at about (0, 0.9, 5.3) looking at the origin).
    private func visibleSatellite(presence: Float, material: MaterialFamily = .pearl) -> StructureState {
        StructureState(layer: .satellite, slot: 1, center: SIMD3(1.6, 0.5, 2.0), scale: 0.4,
                       presence: presence, seed: 11, detail: 1, lobeSpread: 1, material: material, tint: 0)
    }

    @Test func structureAtZeroPresenceIsInvisible() throws {
        // Particles off: they would react to the extra structure's field.
        let anchorOnly = try render(worldTime: 0, structures: [.anchor], particleBrightness: 0)
        let withHidden = try render(worldTime: 0, structures: [.anchor, visibleSatellite(presence: 0)],
                                    particleBrightness: 0)
        #expect(anchorOnly == withHidden, "a structure at presence 0 must leave no trace")
    }

    @Test func presentStructureAppearsInFrame() throws {
        let anchorOnly = try render(worldTime: 0, structures: [.anchor], particleBrightness: 0)
        let withSatellite = try render(worldTime: 0, structures: [.anchor, visibleSatellite(presence: 1)],
                                       particleBrightness: 0)
        var changed = 0
        for i in stride(from: 0, to: anchorOnly.count, by: 4)
        where abs(Int(anchorOnly[i]) - Int(withSatellite[i])) + abs(Int(anchorOnly[i + 1]) - Int(withSatellite[i + 1])) > 12 {
            changed += 1
        }
        // The satellite covers a few percent of the 160×100 frame.
        #expect(changed > 100, "only \(changed) pixels changed")
        #expect(changed < Self.width * Self.height / 3, "\(changed) pixels changed: far too many")
    }

    @Test func structuresAreSortedNearToFar() {
        let camera = SIMD3<Float>(0, 0, 10)
        let near = StructureState(layer: .middle, slot: 3, center: SIMD3(0, 0, 7), scale: 0.5,
                                  presence: 1, seed: 1, detail: 1, lobeSpread: 1, material: .pearl, tint: 0)
        let far = StructureState(layer: .distant, slot: 5, center: SIMD3(0, 0, -20), scale: 2,
                                 presence: 1, seed: 2, detail: 1, lobeSpread: 1, material: .velvet, tint: 1)
        let sorted = FrameRenderer.sortedNearToFar([far, .anchor, near], from: camera)
        #expect(sorted.map(\.slot) == [3, 0, 5])
    }

    // MARK: Materials and lighting (milestone 2.4)

    @Test func materialFamiliesLookDifferent() throws {
        func frame(_ family: MaterialFamily) throws -> [UInt8] {
            try render(worldTime: 0, structures: [.anchor, visibleSatellite(presence: 1, material: family)],
                       particleBrightness: 0)
        }
        let frames = try MaterialFamily.allCases.map(frame)
        for i in frames.indices {
            for j in frames.indices where j > i {
                #expect(frames[i] != frames[j], "\(MaterialFamily.allCases[i]) and \(MaterialFamily.allCases[j]) render alike")
            }
        }
        // Only luminous structures emit light of their own.
        for family in MaterialFamily.allCases {
            let m = Materials.surface(family: family, tint: 0.5, palette: LightingCycle.moods[2])
            #expect((m.emission.x + m.emission.y + m.emission.z > 0) == (family == .luminous))
        }
    }

    @Test func paletteChangesTheWholeFrame() throws {
        var dusk = LightingState.initial
        dusk.palette = LightingCycle.moods[1]
        let abyss = try render(worldTime: 0, structures: [.anchor], particleBrightness: 0)
        let tinted = try render(worldTime: 0, structures: [.anchor], particleBrightness: 0, lighting: dusk)
        // Red/blue balance shifts toward red under the dusk palette.
        func redMinusBlue(_ bytes: [UInt8]) -> Int {
            stride(from: 0, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1 + 2]) - Int(bytes[$1]) }
        }
        #expect(redMinusBlue(tinted) > redMinusBlue(abyss))
    }

    @Test func pearlUnderTheFirstMoodMatchesThePhase2Material() {
        // Guards the "no visual regression" promise of TD-014 for the anchor.
        let m = Materials.surface(family: .pearl, tint: 0, palette: LightingCycle.moods[0])
        #expect(m.albedoWrap == SIMD4(0.05, 0.11, 0.16, 0.55))
        #expect(m.transmission == SIMD4(0.30, 0.55, 0.65, 0.35))
        #expect(m.film == SIMD4(0, 0.15, 0.30, 0.55))
        #expect(m.emission == .zero)
        #expect(m.response == SIMD4(48, 0.45, 0, 1))
        #expect(m.optics == .zero)
    }

    // MARK: Atmosphere (milestone 2.5)

    /// A middle-layer form straight ahead of the t = 0 camera, ~20 units away.
    private var distantForm: StructureState {
        StructureState(layer: .middle, slot: 3, center: SIMD3(0, 0.6, -15), scale: 1.2,
                       presence: 1, seed: 5, detail: 1, lobeSpread: 1, material: .pearl, tint: 0)
    }

    private func lighting(density: Float, scattering: Float) -> LightingState {
        var lighting = LightingState.initial
        lighting.palette.fogDensity = density
        lighting.palette.scattering = scattering
        return lighting
    }

    @Test func denserFogHidesDistantForms() throws {
        // How many pixels the distant form changes, against an empty frame,
        // under thin and thick fog: thick fog must hide much more of it.
        func visiblePixels(density: Float) throws -> Int {
            let light = lighting(density: density, scattering: 0)
            let empty = try render(worldTime: 0, structures: [], particleBrightness: 0, lighting: light)
            let withForm = try render(worldTime: 0, structures: [distantForm], particleBrightness: 0, lighting: light)
            var count = 0
            for i in stride(from: 0, to: empty.count, by: 4) {
                var largest = 0
                for channel in 0..<3 {
                    largest = max(largest, abs(Int(empty[i + channel]) - Int(withForm[i + channel])))
                }
                if largest > 6 { count += 1 }
            }
            return count
        }
        let thin = try visiblePixels(density: 0.02)
        let thick = try visiblePixels(density: 0.5)
        #expect(thin > 50, "the form should show through thin fog (\(thin) pixels)")
        #expect(thick < thin / 2, "thick fog should hide it (\(thick) vs \(thin) pixels)")
    }

    @Test func fogScattersTheKeyLight() throws {
        // Key light shining from behind the scene toward the camera: forward
        // scattering must brighten the frame, most strongly toward the light.
        var dark = lighting(density: 0.07, scattering: 0)
        dark.keyDirection = simd_normalize(SIMD3(0, 0.45, -1))
        var lit = dark
        lit.palette.scattering = 0.01
        let a = try render(worldTime: 0, structures: [], particleBrightness: 0, lighting: dark)
        let b = try render(worldTime: 0, structures: [], particleBrightness: 0, lighting: lit)
        func energy(_ bytes: [UInt8], rows: Range<Int>) -> Int {
            var total = 0
            for y in rows {
                for x in 0..<Self.width {
                    let i = (y * Self.width + x) * 4
                    total += Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])
                }
            }
            return total
        }
        let top = 0..<(Self.height / 3), bottom = (2 * Self.height / 3)..<Self.height
        #expect(energy(b, rows: 0..<Self.height) > energy(a, rows: 0..<Self.height))
        // The light is above the view axis, so the glow gains more at the top.
        #expect(energy(b, rows: top) - energy(a, rows: top) > energy(b, rows: bottom) - energy(a, rows: bottom))
    }

    @Test func shadowCastersAreTheAnchorAndSatellitesBySlot() {
        let satellite = StructureState(layer: .satellite, slot: 2, center: SIMD3(3, 1, 0), scale: 0.25,
                                       presence: 0.5, seed: 1, detail: 1, lobeSpread: 1, material: .glass, tint: 0)
        let casters = FrameRenderer.shadowCasters([distantForm, satellite, .anchor])
        #expect(casters.0 == SIMD4(0, 0, 0, 1.4))                // anchor, slot 0
        #expect(casters.1 == .zero)                            // slot 1 absent
        #expect(abs(casters.2.w - 1.4 * 0.25 * 0.5) < 1e-6)    // radius follows presence
        #expect(SIMD3(casters.2.x, casters.2.y, casters.2.z) == SIMD3(3, 1, 0))
    }

    @Test func lobesStayInsideTheBoundingRadius() {
        // At the maximum spread (1, the anchor's) the lobe spheres reach at most
        // ~2.99 local units, inside kOrganismBoundingRadius (3). The domain warp
        // can still push a surface slightly beyond in rare alignments (known
        // issue, unchanged since Phase 1).
        var extent: Float = 0
        for step in 0..<20_000 {
            for lobe in FrameRenderer.organismLobes(time: Double(step) * 0.37, spread: 1) {
                extent = max(extent, simd_length(SIMD3(lobe.x, lobe.y, lobe.z)) + lobe.w)
            }
        }
        #expect(extent <= 3.0, "lobes reach \(extent)")
    }

    // MARK: Composition (milestone 2.6)

    @Test func calmZoneQuietsOnlyItsRegion() throws {
        // A calm zone over the left half; same camera, so only the post
        // treatment differs.
        var layout = CompositionLayout.unconstrained
        layout.zones = [.init(minX: 0, minY: 0, maxX: 0.5, maxY: 1, kind: .desktopIcons)]
        let open = try render(worldTime: 0)
        let calm = try render(worldTime: 0, composition: layout)

        func energy(_ bytes: [UInt8], columns: Range<Int>) -> Int {
            var sum = 0
            for y in 0..<Self.height { for x in columns { sum += luminance(bytes, x: x, y: y) } }
            return sum
        }
        let inside = 0..<(Self.width / 2)
        let farOutside = (Self.width * 3 / 4)..<Self.width       // beyond the feather
        #expect(energy(calm, columns: inside) < energy(open, columns: inside) * 9 / 10,
                "calm zone must be visibly quieter")
        #expect(energy(calm, columns: farOutside) == energy(open, columns: farOutside),
                "outside the zone and its feather nothing changes")
    }

    @Test func calmZonesBecomeShaderRectangles() {
        let zones = PostProcessPass.calmZones(.typicalLaptop)
        #expect(zones.0 != .zero && zones.1 != .zero && zones.2 != .zero)
        #expect(zones.3 == .zero)
        #expect(PostProcessPass.calmZones(.unconstrained) == (.zero, .zero, .zero, .zero))
    }

    // MARK: Helpers

    private func render(worldTime: Double, structures: [StructureState]? = nil,
                        particleBrightness: Float = 1, lighting: LightingState? = nil,
                        composition: CompositionLayout = .unconstrained) throws -> [UInt8] {
        let context = try RenderContext()
        let renderer = try FrameRenderer(context: context, quality: .standard)
        var state = EnvironmentState()
        state.worldTime = worldTime
        state.seed = 3.7
        state.particleBrightness = particleBrightness
        if let structures { state.structures = structures }
        if let lighting { state.lighting = lighting }
        state.composition = composition
        state.camera = AutonomousCameraRig().camera(at: worldTime)

        let texture = try makeOutputTexture(context)
        let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
        try renderer.encodeFrame(into: commandBuffer, state: state, output: texture)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)
        #expect(commandBuffer.error == nil)

        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        texture.getBytes(&bytes, bytesPerRow: Self.width * 4,
                         from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return bytes
    }

    private func makeOutputTexture(_ context: RenderContext) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderContext.outputPixelFormat, width: Self.width, height: Self.height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        return try #require(context.device.makeTexture(descriptor: descriptor))
    }

    /// Copies the GPU-private particle buffer into CPU-visible memory.
    private func readParticles(_ renderer: FrameRenderer, _ context: RenderContext) throws -> [Particle] {
        let source = renderer.particles.particleBuffer
        let staging = try #require(context.device.makeBuffer(length: source.length, options: .storageModeShared))
        let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: source, sourceOffset: 0, to: staging, destinationOffset: 0, size: source.length)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let count = renderer.particles.capacity
        return Array(UnsafeBufferPointer(start: staging.contents().bindMemory(to: Particle.self, capacity: count),
                                         count: count))
    }

    private func averageLuminance(_ pixels: [UInt8], x0: Int, y0: Int, size: Int) -> Int {
        var sum = 0
        for y in y0..<(y0 + size) { for x in x0..<(x0 + size) { sum += luminance(pixels, x: x, y: y) } }
        return sum / (size * size)
    }

    /// Average of B, G, R for a BGRA8 pixel.
    private func luminance(_ pixels: [UInt8], x: Int, y: Int) -> Int {
        let i = (y * Self.width + x) * 4
        return (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
    }
}
