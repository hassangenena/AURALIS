import Testing
import Metal
@testable import AURALIS

/// Renders the real organic shader into an offscreen texture and inspects the
/// pixels. This verifies shader compilation, pipeline creation, the Swift ↔
/// Metal uniform layout, and that the scene is visible and animated.
@Suite(.serialized)
struct MetalPipelineTests {
    private static let width = 160
    private static let height = 100

    /// Must equal the MSL layout of FrameUniforms: 4 × float3 (16 B each),
    /// float2 (8 B), 6 × 4-byte scalars, padded to 16-byte alignment = 96 B.
    @Test func uniformLayoutMatchesMetal() {
        #expect(MemoryLayout<FrameUniforms>.stride == 96)
        #expect(MemoryLayout<FrameUniforms>.alignment == 16)
    }

    @Test func contextBuildsPipeline() throws {
        let context = try RenderContext()
        #expect(context.organicPipeline.device === context.device)
    }

    @Test func rendersAVisibleOrganism() throws {
        let pixels = try render(worldTime: 12)
        let center = luminance(pixels, x: Self.width / 2, y: Self.height / 2)
        let corner = luminance(pixels, x: 2, y: 2)
        // The organism sits at the centre of frame and is lit; the corner is dark atmosphere.
        #expect(center > corner + 10, "center \(center) should be clearly brighter than corner \(corner)")
        #expect(corner < 40, "background should stay dark, got \(corner)")
    }

    @Test func outputChangesOverTime() throws {
        let early = try render(worldTime: 5)
        let later = try render(worldTime: 25)
        let changed = zip(early, later).filter { abs(Int($0) - Int($1)) > 2 }.count
        // A meaningful share of pixels should differ: the world evolves on its own.
        #expect(changed > early.count / 50, "only \(changed) channel values changed")
    }

    @Test func identicalStateRendersIdentically() throws {
        // Paused time must produce a stable image (no hidden time dependence).
        #expect(try render(worldTime: 9) == render(worldTime: 9))
    }

    // MARK: Helpers

    private func render(worldTime: Double) throws -> [UInt8] {
        let context = try RenderContext()
        var state = EnvironmentState()
        state.worldTime = worldTime
        state.seed = 3.7
        state.camera = AutonomousCameraRig().camera(at: worldTime)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderContext.colorPixelFormat, width: Self.width, height: Self.height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(context.device.makeTexture(descriptor: descriptor))

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
        let encoded = OrganicPass(context: context).encode(
            into: commandBuffer, passDescriptor: pass, state: state,
            targetSize: SIMD2(Float(Self.width), Float(Self.height)), quality: .standard)
        #expect(encoded)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)
        #expect(commandBuffer.error == nil)

        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        texture.getBytes(&bytes, bytesPerRow: Self.width * 4,
                         from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return bytes
    }

    /// Average of B, G, R for a BGRA8 pixel.
    private func luminance(_ pixels: [UInt8], x: Int, y: Int) -> Int {
        let i = (y * Self.width + x) * 4
        return (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
    }
}
