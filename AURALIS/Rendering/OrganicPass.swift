import Metal
import simd

/// Encodes the organic raymarching pass into an arbitrary render target.
///
/// Knows nothing about windows, views or displays: it takes an
/// `EnvironmentState`, a target size and a pass descriptor. That keeps it
/// usable from `MetalRenderer` (on screen) and from tests (offscreen).
struct OrganicPass {
    let context: RenderContext

    /// Builds the GPU constants for one frame.
    static func makeUniforms(state: EnvironmentState, targetSize: SIMD2<Float>, quality: RenderQuality) -> FrameUniforms {
        let basis = CameraBasis(camera: state.camera)
        let aspect = targetSize.y > 0 ? targetSize.x / targetSize.y : 1
        return FrameUniforms(
            cameraPosition: state.camera.position,
            cameraForward: basis.forward,
            cameraRight: basis.right,
            cameraUp: basis.up,
            resolution: targetSize,
            // Float precision: world time stays well under 2^24 s (~194 days)
            // of continuous running before it loses sub-millisecond accuracy.
            time: Float(state.worldTime),
            tanHalfFov: tan(state.camera.verticalFieldOfView * 0.5),
            aspect: aspect,
            deformation: state.deformationAmount,
            seed: state.seed,
            maxSteps: Int32(quality.maxRaymarchSteps)
        )
    }

    /// Encodes the pass. Returns `false` if the encoder could not be created.
    @discardableResult
    func encode(into commandBuffer: MTLCommandBuffer,
                passDescriptor: MTLRenderPassDescriptor,
                state: EnvironmentState,
                targetSize: SIMD2<Float>,
                quality: RenderQuality) -> Bool {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }
        encoder.label = "Organic pass"
        var uniforms = Self.makeUniforms(state: state, targetSize: targetSize, quality: quality)
        encoder.setRenderPipelineState(context.organicPipeline)
        // Uniforms are < 4 KB, so setFragmentBytes is the cheapest path: no
        // buffer allocation or CPU/GPU synchronisation is needed.
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
