import simd

/// The single snapshot of "what the world looks like right now".
///
/// Every visual system reads from this value; only the simulation (and, from
/// Phase 4, the BehaviorEngine) writes to it. It is a plain value type so a
/// frame can copy it cheaply and render without locking.
struct EnvironmentState: Equatable, Sendable {
    // MARK: Time

    /// World time in seconds. Advances only while the simulation runs, so it
    /// freezes on pause and never jumps when rendering resumes.
    var worldTime: Double = 0
    /// World time advanced by the most recent step (0 before the first step).
    /// GPU simulations (particles) integrate with this.
    var deltaTime: Double = 0
    /// Number of simulation steps taken. Useful for diagnostics and tests.
    var frameIndex: UInt64 = 0
    /// Global multiplier for how fast the world evolves (1 = nominal).
    var evolutionSpeed: Float = 1
    /// Deterministic seed that varies the procedural world between sessions.
    var seed: Float = 0

    // MARK: Geometry

    /// Strength of the organic surface deformation (0 = smooth blob).
    var deformationAmount: Float = 1
    /// Structures currently in the world (anchor first), from WorldGenerator.
    var structures: [StructureState] = [StructureState.anchor]

    // MARK: Light

    /// Key-light direction and colour palette, from LightingCycle.
    var lighting = LightingState.initial

    // MARK: Particles

    /// Particle flow speed multiplier (1 = nominal).
    var particleFlow: Float = 1
    /// Particle light multiplier (0 hides particles).
    var particleBrightness: Float = 1

    // MARK: Light and post-processing

    /// Linear exposure before tone mapping.
    var exposure: Float = 1
    /// How strongly highlights bloom (0 disables the effect visually).
    var bloomStrength: Float = 0.55
    /// Corner darkening, 0…1.
    var vignette: Float = 0.35

    // MARK: Camera

    /// Camera that observes the world this frame.
    var camera = CameraState()

    // MARK: Composition

    /// The screen being composed for: calm zones and subject placement (2.6).
    var composition = CompositionLayout.unconstrained
    /// Where the camera currently frames the anchor (NDC). Eases toward
    /// `composition.subjectPosition`, so a layout change never jumps the view.
    var framing = SIMD2<Float>.zero
}

/// Minimal camera description shared between the simulation and renderer.
struct CameraState: Equatable, Sendable {
    var position = SIMD3<Float>(0, 0, 5)
    var target = SIMD3<Float>(0, 0, 0)
    var up = SIMD3<Float>(0, 1, 0)
    /// Vertical field of view in radians.
    var verticalFieldOfView: Float = 0.75
}
