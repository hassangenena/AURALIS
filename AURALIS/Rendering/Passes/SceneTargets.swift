import Metal

/// Intermediate render targets for one output size. Recreated only when the
/// drawable size changes (display change / render-scale change).
struct SceneTargets {
    let width: Int
    let height: Int
    /// Linear HDR radiance of the scene plus particles.
    let hdrColor: MTLTexture
    /// Distance from the camera along each pixel's ray (1e4 = nothing hit).
    let sceneDepth: MTLTexture
    /// Quarter-resolution bright-pass, then its Gaussian-blurred copy.
    let bloomPrefiltered: MTLTexture
    let bloomBlurred: MTLTexture

    init(device: MTLDevice, width: Int, height: Int) throws {
        self.width = width
        self.height = height
        hdrColor = try Self.makeTexture(device, RenderContext.hdrPixelFormat, width, height,
                                        [.renderTarget, .shaderRead], "Scene HDR")
        sceneDepth = try Self.makeTexture(device, RenderContext.depthPixelFormat, width, height,
                                          [.renderTarget, .shaderRead], "Scene depth")
        let bloomWidth = max(1, width / 4), bloomHeight = max(1, height / 4)
        bloomPrefiltered = try Self.makeTexture(device, RenderContext.hdrPixelFormat, bloomWidth, bloomHeight,
                                                [.renderTarget, .shaderRead], "Bloom prefilter")
        // MPS writes its result from a compute kernel, hence shaderWrite.
        bloomBlurred = try Self.makeTexture(device, RenderContext.hdrPixelFormat, bloomWidth, bloomHeight,
                                            [.shaderRead, .shaderWrite], "Bloom blurred")
    }

    private static func makeTexture(_ device: MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int,
                                    _ usage: MTLTextureUsage, _ label: String) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .private   // GPU-only: never read back by the CPU
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RenderSetupError.resourceAllocationFailed("\(label) \(width)×\(height)")
        }
        texture.label = label
        return texture
    }
}
