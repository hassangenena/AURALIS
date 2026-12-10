import simd

/// The single snapshot of "what the world looks like right now".
///
/// Every visual system reads from this value; only the simulation (and, from
/// Phase 4, the BehaviorEngine) writes to it. It is a plain value type so a
/// frame can copy it cheaply and render without locking.
struct EnvironmentState: Equatable, Sendable {
    /// World time in seconds. Advances only while the simulation runs, so it
    /// freezes on pause and never jumps when rendering resumes.
    var worldTime: Double = 0

    /// Number of simulation steps taken. Useful for diagnostics and tests.
    var frameIndex: UInt64 = 0

    /// Global multiplier for how fast the world evolves (1 = nominal).
    var evolutionSpeed: Float = 1

    /// Strength of the organic surface deformation (0 = smooth blob).
    var deformationAmount: Float = 1

    /// Deterministic seed that varies the procedural world between sessions.
    var seed: Float = 0

    /// Camera that observes the world this frame.
    var camera = CameraState()
}

/// Minimal camera description shared between the simulation and renderer.
struct CameraState: Equatable, Sendable {
    var position = SIMD3<Float>(0, 0, 5)
    var target = SIMD3<Float>(0, 0, 0)
    var up = SIMD3<Float>(0, 1, 0)
    /// Vertical field of view in radians.
    var verticalFieldOfView: Float = 0.75
}
