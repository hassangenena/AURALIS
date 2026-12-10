import Metal
import MetalPerformanceShaders

/// Bloom (bright-pass → Gaussian blur at quarter resolution) and the final
/// composite to the output texture (exposure, vignette, tone map, dither).
final class PostProcessPass {
    private let prefilterPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let blur: MPSImageGaussianBlur

    init(context: RenderContext, bloomSigma: Float) throws {
        prefilterPipeline = try context.makeRenderPipeline(
            label: "Bloom prefilter",
            vertex: "auralis_fullscreenVertex",
            fragment: "auralis_bloomPrefilter",
            colorFormats: [RenderContext.hdrPixelFormat])
        compositePipeline = try context.makeRenderPipeline(
            label: "Composite",
            vertex: "auralis_fullscreenVertex",
            fragment: "auralis_composite",
            colorFormats: [RenderContext.outputPixelFormat])
        // Apple's tuned separable Gaussian; avoids hand-writing blur kernels.
        blur = MPSImageGaussianBlur(device: context.device, sigma: bloomSigma)
        blur.edgeMode = .clamp
    }

    func encode(into commandBuffer: MTLCommandBuffer, targets: SceneTargets,
                output: MTLTexture, state: EnvironmentState) {
        var post = PostUniforms(
            sourceTexelSize: SIMD2(1 / Float(targets.width), 1 / Float(targets.height)),
            bloomThreshold: 0.35,
            bloomStrength: state.bloomStrength,
            exposure: state.exposure,
            vignette: state.vignette,
            _padding0: 0, _padding1: 0)

        // 1. Bright-pass + 4× downsample.
        let prefilter = MTLRenderPassDescriptor()
        prefilter.colorAttachments[0].texture = targets.bloomPrefiltered
        prefilter.colorAttachments[0].loadAction = .dontCare
        prefilter.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: prefilter) {
            encoder.label = "Bloom prefilter"
            encoder.setRenderPipelineState(prefilterPipeline)
            encoder.setFragmentTexture(targets.hdrColor, index: 0)
            encoder.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // 2. Blur.
        blur.encode(commandBuffer: commandBuffer,
                    sourceTexture: targets.bloomPrefiltered,
                    destinationTexture: targets.bloomBlurred)

        // 3. Composite to the output.
        let composite = MTLRenderPassDescriptor()
        composite.colorAttachments[0].texture = output
        composite.colorAttachments[0].loadAction = .dontCare
        composite.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: composite) {
            encoder.label = "Composite"
            encoder.setRenderPipelineState(compositePipeline)
            encoder.setFragmentTexture(targets.hdrColor, index: 0)
            encoder.setFragmentTexture(targets.bloomBlurred, index: 1)
            encoder.setFragmentBytes(&post, length: MemoryLayout<PostUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }
}
