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
    /// Strength of the large-scale domain warp that makes forms flow and
    /// twist (0.55 = nominal).
    var warpAmount: Float = 0.55
    /// Clock of the fine surface drift. Advances with world time, faster
    /// while music moves the surface (milestone 4.2).
    var surfaceTime: Double = 0
    /// Clock the autonomous camera follows. Advances with world time,
    /// faster while the music is energetic (milestone 4.2).
    var cameraTime: Double = 0
    /// Amplitude of the music-driven camera float, 0…1 (0 = none).
    var cameraFloat: Float = 0
    /// Amount of the music-driven camera push toward the subject, 0…1
    /// (kicks, 5.1). Kept so each display's camera can apply it (5.2).
    var cameraPunch: Float = 0
    /// Scale applied to every structure (1 = as the generator made them).
    var structureScale: Float = 1
    /// White balance of lights and atmosphere: 0 = the palette as is,
    /// positive cooler, negative warmer (−1…1).
    var colorTemperature: Float = 0
    /// Music-driven changes of the organisms' form, skin and inner light
    /// (5.1c). All zero without music.
    var organism = OrganismState()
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
    /// Share of the particle buffer simulated and drawn (user setting, 5.1).
    var particleDensity: Float = 1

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

/// Music-driven organism changes (5.1c). Amounts are 0…1 (stretch and
/// growth may go slightly negative: the body squats, the lobes pull in);
/// the shader turns them into geometry (Shaders/Organism.h).
struct OrganismState: Equatable, Sendable {
    /// Twist about the vertical axis.
    var twist: Float = 0
    /// Vertical elongation (volume roughly kept).
    var stretch: Float = 0
    /// Skin shiver: a finer layer of the surface noise rises (hi-hats).
    var ripple: Float = 0
    /// Wrinkles: creases along the surface noise (harmony).
    var ridges: Float = 0
    /// Lobes reach outward and swell.
    var growth: Float = 0
    /// Glowing veins inside the body.
    var innerLight: Float = 0
    /// Colour of the inner light (linear), from the music's harmonic centre.
    var innerColor = SIMD3<Float>(0.6, 0.8, 1.0)
}
