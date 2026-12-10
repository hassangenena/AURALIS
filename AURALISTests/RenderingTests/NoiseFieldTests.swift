import Testing
import Metal
@testable import AURALIS

/// Verifies the baked noise textures (TD-012): the bake runs, values are in
/// range, and the fields tile seamlessly. A seam would appear as a visible
/// crease in the organism wherever the sampled coordinate wraps.
@Suite(.serialized)
struct NoiseFieldTests {
    @Test func warpFieldIsBakedInRangeAndTileable() throws {
        let values = try bakeAndRead(\.warpField, resolution: NoiseFields.warpResolution, channels: 4)
        try checkField(values, resolution: NoiseFields.warpResolution, channels: 4, usedChannels: 3)
    }

    @Test func detailFieldIsBakedInRangeAndTileable() throws {
        let values = try bakeAndRead(\.detailField, resolution: NoiseFields.detailResolution, channels: 1)
        try checkField(values, resolution: NoiseFields.detailResolution, channels: 1, usedChannels: 1)
    }

    // MARK: Helpers

    private func checkField(_ values: [Float], resolution r: Int, channels: Int, usedChannels: Int) throws {
        func value(_ x: Int, _ y: Int, _ z: Int, _ c: Int) -> Float {
            values[((z * r + y) * r + x) * channels + c]
        }
        // Range and non-triviality.
        var minimum = Float.infinity, maximum = -Float.infinity
        for v in values.enumerated() where v.offset % channels < usedChannels {
            minimum = min(minimum, v.element); maximum = max(maximum, v.element)
        }
        #expect(minimum >= -1.7 && maximum <= 1.7, "noise out of range: [\(minimum), \(maximum)]")
        #expect(maximum - minimum > 0.5, "field looks unbaked or flat: [\(minimum), \(maximum)]")

        // Seamless tiling: the step across the wrap (last texel → first) must
        // look like any ordinary neighbouring step, along every axis.
        var interiorStep: Float = 0, wrapStep: Float = 0, samples = 0
        for a in stride(from: 0, to: r, by: max(1, r / 16)) {
            for b in stride(from: 0, to: r, by: max(1, r / 16)) {
                for c in 0..<usedChannels {
                    interiorStep += abs(value(r / 2, a, b, c) - value(r / 2 - 1, a, b, c))
                    wrapStep += abs(value(0, a, b, c) - value(r - 1, a, b, c))
                    interiorStep += abs(value(a, r / 2, b, c) - value(a, r / 2 - 1, b, c))
                    wrapStep += abs(value(a, 0, b, c) - value(a, r - 1, b, c))
                    interiorStep += abs(value(a, b, r / 2, c) - value(a, b, r / 2 - 1, c))
                    wrapStep += abs(value(a, b, 0, c) - value(a, b, r - 1, c))
                    samples += 3
                }
            }
        }
        let meanInterior = interiorStep / Float(samples), meanWrap = wrapStep / Float(samples)
        #expect(meanWrap < meanInterior * 2, "seam at wrap: mean step \(meanWrap) vs interior \(meanInterior)")
    }

    /// Bakes the fields and copies one into CPU memory as Float values.
    private func bakeAndRead(_ field: KeyPath<NoiseFields, MTLTexture>, resolution r: Int, channels: Int) throws -> [Float] {
        let context = try RenderContext()
        let fields = try NoiseFields(context: context)
        let texture = fields[keyPath: field]
        let bytesPerRow = r * channels * MemoryLayout<Float16>.stride
        let bytesPerImage = bytesPerRow * r
        let staging = try #require(context.device.makeBuffer(length: bytesPerImage * r, options: .storageModeShared))

        let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
        fields.encodeBakeIfNeeded(into: commandBuffer)
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: r, height: r, depth: r),
                  to: staging, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerImage)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
        #expect(fields.isBaked)

        let count = r * r * r * channels
        let halves = UnsafeBufferPointer(start: staging.contents().bindMemory(to: Float16.self, capacity: count), count: count)
        return halves.map(Float.init)
    }
}
