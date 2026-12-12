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
    /// Intermediate targets per output size (5.2: displays of different
    /// sizes share this renderer), most recently used last.
    private var targetCache: [SceneTargets] = []
    static let maximumCachedTargets = 4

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
                                         particleCount: Self.activeParticles(capacity: particles.capacity,
                                                                             density: state.particleDensity))

        let ordered = Self.sortedNearToFar(state.structures, from: state.camera.position)
        var structures = Self.makeStructureData(ordered, worldTime: state.worldTime,
                                                palette: state.lighting.palette, growth: state.organism.growth)
        uniforms.structureCount = Int32(min(ordered.count, Self.maxStructures))
        // Fog drift clock, wrapped so float precision never degrades the
        // volume's motion (the fog field tiles every 8 noise cells anyway).
        uniforms.lighting.atmosphere.w = Float(state.worldTime.truncatingRemainder(dividingBy: Self.fogClockWrap))
        uniforms.lighting.shadowCasters = Self.shadowCasters(state.structures)

        noise.encodeBakeIfNeeded(into: commandBuffer)   // first frame only
        particles.encodeSimulation(into: commandBuffer, noise: noise, structures: &structures, uniforms: &uniforms)
        scenePass.encode(into: commandBuffer, targets: targets, noise: noise, structures: &structures, uniforms: &uniforms)
        particles.encodeDraw(into: commandBuffer, targets: targets, uniforms: &uniforms)
        postPass.encode(into: commandBuffer, targets: targets, output: output, state: state)
    }

    private func targets(width: Int, height: Int) throws -> SceneTargets {
        if let index = targetCache.firstIndex(where: { $0.width == width && $0.height == height }) {
            let found = targetCache[index]
            if index != targetCache.count - 1 {
                targetCache.remove(at: index)
                targetCache.append(found)
            }
            return found
        }
        let fresh = try SceneTargets(device: context.device, width: width, height: height)
        targetCache.append(fresh)
        if targetCache.count > Self.maximumCachedTargets { targetCache.removeFirst() }
        return fresh
    }

    /// Number of target sets held (tests).
    var cachedTargetCount: Int { targetCache.count }

    /// Wrap period of the fog drift clock: the fog's drift (shader
    /// `kFogWind`) moves a whole number of texture periods in this time, so the
    /// wrap is seamless.
    static let fogClockWrap: Double = 8000

    /// Matches kAuralisShadowCasters in ShaderTypes.h.
    static let maxShadowCasters = Int(kAuralisShadowCasters)

    /// The structures whose shadows show in the fog: the anchor and the two
    /// satellite slots (slots 0…2), which sit close enough for their shafts to
    /// matter. Chosen by SLOT, not by distance, so a caster never swaps out
    /// abruptly as the camera moves; its shadow radius (≈ the body's core)
    /// follows presence, so shafts emerge and dissolve with the form.
    static func shadowCasters(_ structures: [StructureState])
        -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        var casters = [SIMD4<Float>](repeating: .zero, count: maxShadowCasters)
        for structure in structures where structure.slot < maxShadowCasters {
            casters[structure.slot] = SIMD4(structure.center, 1.4 * structure.scale * structure.presence)
        }
        return (casters[0], casters[1], casters[2])
    }

    /// Matches kAuralisMaxStructures in ShaderTypes.h.
    static let maxStructures = Int(kAuralisMaxStructures)

    /// Orders structures by the near edge of their bounding sphere, so the
    /// scene shader meets the frontmost surface first and can skip the rest.
    static func sortedNearToFar(_ structures: [StructureState], from camera: SIMD3<Float>) -> [StructureState] {
        structures.sorted {
            simd_distance($0.center, camera) - $0.boundingRadius < simd_distance($1.center, camera) - $1.boundingRadius
        }
    }

    /// GPU layout of the world's structures, always `maxStructures` entries
    /// (a fixed-size upload; unused entries are zero and never read).
    static func makeStructureData(_ structures: [StructureState], worldTime: Double,
                                  palette: ScenePalette, growth: Float = 0) -> [StructureData] {
        var data = [StructureData](repeating: StructureData(), count: maxStructures)
        for (index, structure) in structures.prefix(maxStructures).enumerated() {
            // Each structure runs on its own clock phase so forms never move in sync.
            let clock = worldTime + Double(structure.seed) * 13
            let lobes = grown(organismLobes(time: clock, spread: structure.lobeSpread), by: growth)
            data[index] = StructureData(
                centerScale: SIMD4(structure.center, structure.scale),
                parameters: SIMD4(structure.presence, structure.seed, structure.detail, Float(clock)),
                lobes: (lobes[0], lobes[1], lobes[2], lobes[3]),
                material: Materials.surface(family: structure.material, tint: structure.tint, palette: palette))
        }
        return data
    }

    /// The organism's four lobes at `time`, in local units: xyz = centre,
    /// w = radius. Slow orbits with mutually incommensurate rates, so the body
    /// never visibly repeats. Used by the SDF in Shaders/Organism.h.
    static func organismLobes(time: Double, spread: Float) -> [SIMD4<Float>] {
        (0..<4).map { i in
            let fi = Double(i)
            let rate = 0.11 + 0.037 * fi
            let center = SIMD3<Float>(Float(sin(time * rate + fi * 1.7)),
                                      Float(cos(time * rate * 1.31 + fi * 2.3) * 0.8),
                                      Float(sin(time * rate * 0.77 + fi * 4.1)))
                * Float(1 + 0.18 * fi) * spread
            let radius = Float(0.62 - 0.07 * fi + 0.08 * sin(time * 0.21 + fi))
            return SIMD4(center, radius)
        }
    }

    /// Lobes reaching outward and swelling with `growth` (5.1c), kept
    /// inside the bounding sphere the shaders assume (with a margin for
    /// surface detail and warp).
    static func grown(_ lobes: [SIMD4<Float>], by growth: Float) -> [SIMD4<Float>] {
        guard growth != 0, growth.isFinite else { return lobes }
        let g = min(max(growth, -0.3), 1)
        return lobes.map { lobe in
            let original = SIMD3(lobe.x, lobe.y, lobe.z)
            let radius = lobe.w * (1 + 0.15 * g)
            var center = original * (1 + 0.35 * g)
            // Growth may not push a lobe past the limit (or past where it
            // already was, so the limit never pulls a lobe in at g ≈ 0).
            let allowed = max(simd_length(original) + lobe.w, maximumLobeReach) - radius
            let reach = simd_length(center)
            if reach > allowed, reach > 0 { center *= max(allowed, 0) / reach }
            return SIMD4(center, radius)
        }
    }

    /// Farthest a lobe's surface may reach from the centre (local units);
    /// the shaders' bounding radius is 3.
    static let maximumLobeReach: Float = 2.45

    /// Particles simulated and drawn for a density setting (0…1).
    static func activeParticles(capacity: Int, density: Float) -> Int {
        Int((Float(capacity) * min(max(density, 0), 1)).rounded())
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
            particleCount: Int32(particleCount),
            structureCount: 0,
            surfaceTime: Float(state.surfaceTime),
            warpAmount: state.warpAmount,
            lighting: Materials.sceneLighting(state.lighting),
            organismShape: SIMD4(state.organism.twist, state.organism.stretch,
                                 state.organism.ripple, state.organism.ridges),
            organismLight: SIMD4(state.organism.innerColor * max(state.organism.innerLight, 0), 0)
        )
    }
}
