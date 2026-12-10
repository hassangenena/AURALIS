import Metal

/// Raymarches the organism into the HDR colour and depth targets.
struct ScenePass {
    private let pipeline: MTLRenderPipelineState

    init(context: RenderContext) throws {
        pipeline = try context.makeRenderPipeline(
            label: "Scene raymarch",
            vertex: "auralis_fullscreenVertex",
            fragment: "auralis_sceneFragment",
            colorFormats: [RenderContext.hdrPixelFormat, RenderContext.depthPixelFormat])
    }

    func encode(into commandBuffer: MTLCommandBuffer, targets: SceneTargets, noise: NoiseFields,
                structures: inout [StructureData], uniforms: inout FrameUniforms) {
        let pass = MTLRenderPassDescriptor()
        // The full-screen triangle writes every pixel of both targets: no clear needed.
        pass.colorAttachments[0].texture = targets.hdrColor
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture = targets.sceneDepth
        pass.colorAttachments[1].loadAction = .dontCare
        pass.colorAttachments[1].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Scene"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&structures, length: MemoryLayout<StructureData>.stride * structures.count, index: 1)
        encoder.setFragmentTexture(noise.warpField, index: 0)
        encoder.setFragmentTexture(noise.detailField, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
