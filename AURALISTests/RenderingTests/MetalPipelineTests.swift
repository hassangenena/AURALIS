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
        // 64 (matrix) + 64 (4 × float3) + 8 (float2) + 44 (11 scalars) = 180, padded to 16 → 192.
        #expect(MemoryLayout<FrameUniforms>.stride == 192)
        // Six float4s; the scene and particle passes upload arrays of these.
        #expect(MemoryLayout<StructureData>.stride == 96)
        #expect(MemoryLayout<FrameUniforms>.alignment == 16)
    }

    @Test func particleLayoutMatchesMetal() {
        #expect(MemoryLayout<Particle>.stride == 32)
    }

    @Test func postUniformsLayoutMatchesMetal() {
        #expect(MemoryLayout<PostUniforms>.stride == 32)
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
    private func visibleSatellite(presence: Float) -> StructureState {
        StructureState(layer: .satellite, slot: 1, center: SIMD3(1.6, 0.5, 2.0), scale: 0.4,
                       presence: presence, seed: 11, detail: 1, lobeSpread: 1)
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
                                  presence: 1, seed: 1, detail: 1, lobeSpread: 1)
        let far = StructureState(layer: .distant, slot: 5, center: SIMD3(0, 0, -20), scale: 2,
                                 presence: 1, seed: 2, detail: 1, lobeSpread: 1)
        let sorted = FrameRenderer.sortedNearToFar([far, .anchor, near], from: camera)
        #expect(sorted.map(\.slot) == [3, 0, 5])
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

    // MARK: Helpers

    private func render(worldTime: Double, structures: [StructureState]? = nil,
                        particleBrightness: Float = 1) throws -> [UInt8] {
        let context = try RenderContext()
        let renderer = try FrameRenderer(context: context, quality: .standard)
        var state = EnvironmentState()
        state.worldTime = worldTime
        state.seed = 3.7
        state.particleBrightness = particleBrightness
        if let structures { state.structures = structures }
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
