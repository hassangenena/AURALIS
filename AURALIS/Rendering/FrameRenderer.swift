import Metal
import simd

/// Encodes one complete frame into any output texture:
///
///   [noise bake, first frame] → particles (compute) → scene raymarch (HDR + depth) → particles (additive)
///   → bloom prefilter → Gaussian blur → composite (tone map) → output
///
/// Independent of windows and views: `MetalRenderer` uses it for the desktop,
/// tests use it offscreen. Owns the size-dependent intermediate targets.
final class FrameRenderer {
    let context: RenderContext
    let quality: RenderQuality
    let particles: ParticleSystem
    let noise: NoiseFields
    private let scenePass: ScenePass
    private let postPass: PostProcessPass
    private var targets: SceneTargets?

    init(context: RenderContext, quality: RenderQuality) throws {
        self.context = context
        self.quality = quality
        noise = try NoiseFields(context: context)
        scenePass = try ScenePass(context: context)
        particles = try ParticleSystem(context: context, capacity: quality.particleCount)
        postPass = try PostProcessPass(context: context, bloomSigma: quality.bloomSigma)
    }

    /// Encodes the frame for `state` into `output` (must be `outputPixelFormat`).
    func encodeFrame(into commandBuffer: MTLCommandBuffer, state: EnvironmentState, output: MTLTexture) throws {
        let targets = try targets(width: output.width, height: output.height)
        var uniforms = Self.makeUniforms(state: state,
                                         targetSize: SIMD2(Float(output.width), Float(output.height)),
                                         quality: quality,
                                         particleCount: particles.capacity)

        noise.encodeBakeIfNeeded(into: commandBuffer)   // first frame only
        particles.encodeSimulation(into: commandBuffer, noise: noise, uniforms: &uniforms)
        scenePass.encode(into: commandBuffer, targets: targets, noise: noise, uniforms: &uniforms)
        particles.encodeDraw(into: commandBuffer, targets: targets, uniforms: &uniforms)
        postPass.encode(into: commandBuffer, targets: targets, output: output, state: state)
    }

    private func targets(width: Int, height: Int) throws -> SceneTargets {
        if let targets, targets.width == width, targets.height == height { return targets }
        let fresh = try SceneTargets(device: context.device, width: width, height: height)
        targets = fresh
        return fresh
    }

    /// Builds the GPU constants for one frame.
    static func makeUniforms(state: EnvironmentState, targetSize: SIMD2<Float>,
                             quality: RenderQuality, particleCount: Int) -> FrameUniforms {
        let basis = CameraBasis(camera: state.camera)
        let aspect = targetSize.y > 0 ? targetSize.x / targetSize.y : 1
        let tanHalfFov = tan(state.camera.verticalFieldOfView * 0.5)
        let view = CameraMath.viewMatrix(position: state.camera.position, basis: basis)
        let projection = CameraMath.perspective(tanHalfFov: tanHalfFov, aspect: aspect, near: 0.05, far: 100)
        return FrameUniforms(
            viewProjection: projection * view,
            cameraPosition: state.camera.position,
            cameraForward: basis.forward,
            cameraRight: basis.right,
            cameraUp: basis.up,
            resolution: targetSize,
            // Float precision: world time stays well under 2^24 s (~194 days)
            // of continuous running before it loses sub-millisecond accuracy.
            time: Float(state.worldTime),
            tanHalfFov: tanHalfFov,
            aspect: aspect,
            deformation: state.deformationAmount,
            seed: state.seed,
            maxSteps: Int32(quality.maxRaymarchSteps),
            deltaTime: Float(state.deltaTime),
            particleFlow: state.particleFlow,
            particleBrightness: state.particleBrightness,
            particleCount: Int32(particleCount)
        )
    }
}
