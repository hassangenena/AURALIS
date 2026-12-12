import Metal

/// GPU-resident particle simulation and renderer.
///
/// The particle buffer lives in GPU memory and is never touched by the CPU
/// during normal operation: a compute kernel initialises it once, another
/// advances it every frame, and a point-sprite pass draws it additively into
/// the HDR target. Per frame the CPU only encodes two small commands.
final class ParticleSystem {
    let capacity: Int
    let particleBuffer: MTLBuffer
    private let initializePipeline: MTLComputePipelineState
    private let updatePipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    private var needsInitialization = true

    init(context: RenderContext, capacity: Int) throws {
        self.capacity = max(1, capacity)
        let length = MemoryLayout<Particle>.stride * self.capacity
        guard let buffer = context.device.makeBuffer(length: length, options: .storageModePrivate) else {
            throw RenderSetupError.resourceAllocationFailed("particle buffer (\(length) bytes)")
        }
        buffer.label = "Particles"
        particleBuffer = buffer
        initializePipeline = try context.makeComputePipeline(function: "auralis_particleInitialize")
        updatePipeline = try context.makeComputePipeline(function: "auralis_particleUpdate")
        drawPipeline = try context.makeRenderPipeline(
            label: "Particles",
            vertex: "auralis_particleVertex",
            fragment: "auralis_particleFragment",
            colorFormats: [RenderContext.hdrPixelFormat],
            additive: true)
    }

    /// Re-seeds every particle on the next frame.
    func reset() { needsInitialization = true }

    /// Advances the simulation (initialising it first if needed).
    func encodeSimulation(into commandBuffer: MTLCommandBuffer, noise: NoiseFields,
                          structures: inout [StructureData], uniforms: inout FrameUniforms) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Particle simulation"
        encoder.setBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setBytes(&structures, length: MemoryLayout<StructureData>.stride * structures.count, index: 2)
        encoder.setTexture(noise.warpField, index: 0)
        encoder.setTexture(noise.detailField, index: 1)
        if needsInitialization {
            // Initialise the whole buffer, not just the active share, so a
            // higher density later reveals properly spawned particles.
            var all = uniforms
            all.particleCount = Int32(capacity)
            encoder.setBytes(&all, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            dispatch(initializePipeline, count: capacity, on: encoder)
            encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            needsInitialization = false
            // Within one compute encoder, dispatches touching the same buffer
            // are ordered by Metal's automatic hazard tracking (default
            // serial dispatch type), so update sees initialised data.
        }
        dispatch(updatePipeline, count: Int(uniforms.particleCount), on: encoder)
        encoder.endEncoding()
    }

    /// Draws particles additively on top of the scene, depth-faded against it.
    func encodeDraw(into commandBuffer: MTLCommandBuffer, targets: SceneTargets, uniforms: inout FrameUniforms) {
        guard uniforms.particleCount > 0 else { return }   // particles turned off
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.hdrColor
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Particles"
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentTexture(targets.sceneDepth, index: 0)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Int(uniforms.particleCount))
        encoder.endEncoding()
    }

    private func dispatch(_ pipeline: MTLComputePipelineState, count: Int, on encoder: MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipeline)
        let width = pipeline.threadExecutionWidth
        let threadsPerGroup = MTLSize(width: width * max(1, pipeline.maxTotalThreadsPerThreadgroup / width / 2),
                                      height: 1, depth: 1)
        // dispatchThreads handles the non-multiple tail (Apple GPUs support
        // non-uniform threadgroups); kernels also bounds-check the index.
        encoder.dispatchThreads(MTLSize(width: max(min(count, capacity), 1), height: 1, depth: 1),
                                threadsPerThreadgroup: threadsPerGroup)
    }
}
