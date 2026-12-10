import Metal

/// Precomputed 3D noise textures sampled by the organism SDF (TD-012).
///
/// Baked once on the GPU at startup (a few milliseconds), then read-only.
/// Sizes must match the periods in `Shaders/NoiseFields.h`:
/// 8 texels per noise cell, so trilinear filtering stays smooth.
final class NoiseFields {
    static let warpResolution = 64     // period 8 cells × 8 texels
    static let detailResolution = 128  // period 16 cells × 8 texels

    /// Vector value noise (rgb) driving the domain warp.
    let warpField: MTLTexture
    /// Scalar gradient noise driving fine surface detail.
    let detailField: MTLTexture

    private let bakeWarpPipeline: MTLComputePipelineState
    private let bakeDetailPipeline: MTLComputePipelineState
    private(set) var isBaked = false

    init(context: RenderContext) throws {
        warpField = try Self.makeVolume(context.device, .rgba16Float, Self.warpResolution, "Warp noise field")
        detailField = try Self.makeVolume(context.device, .r16Float, Self.detailResolution, "Detail noise field")
        bakeWarpPipeline = try context.makeComputePipeline(function: "auralis_bakeWarpField")
        bakeDetailPipeline = try context.makeComputePipeline(function: "auralis_bakeDetailField")
    }

    /// Encodes the one-time bake if it has not run yet. Later passes in the
    /// same command buffer read these textures; Metal's hazard tracking orders
    /// them after this compute work.
    func encodeBakeIfNeeded(into commandBuffer: MTLCommandBuffer) {
        guard !isBaked, let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Bake noise fields"
        bake(bakeWarpPipeline, into: warpField, on: encoder)
        bake(bakeDetailPipeline, into: detailField, on: encoder)
        encoder.endEncoding()
        isBaked = true
    }

    private func bake(_ pipeline: MTLComputePipelineState, into texture: MTLTexture, on encoder: MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.dispatchThreads(MTLSize(width: texture.width, height: texture.height, depth: texture.depth),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
    }

    private static func makeVolume(_ device: MTLDevice, _ format: MTLPixelFormat, _ size: Int, _ label: String) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = format
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RenderSetupError.resourceAllocationFailed("\(label) \(size)³")
        }
        texture.label = label
        return texture
    }
}
