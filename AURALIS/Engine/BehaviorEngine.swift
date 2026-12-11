import Foundation

/// Per-target offsets the BehaviorEngine produces (milestone 4.1, TD-020).
/// Zero everywhere means "the world as the simulation made it".
struct BehaviorOutput: Equatable, Sendable {
    private(set) var offsets = [Float](repeating: 0, count: VisualTarget.allCases.count)
    /// 0…1: how much the world is currently listening (rises while music
    /// plays, fades after it stops).
    var presence: Float = 0

    static let neutral = BehaviorOutput()

    subscript(target: VisualTarget) -> Float {
        get { offsets[target.index] }
        set { offsets[target.index] = newValue }
    }

    /// Rate multiplier for a clock-like target (surface or camera motion).
    func rate(_ target: VisualTarget) -> Double { Double(1 + self[target]) }

    /// Applies the offsets to a state whose visual values are the
    /// simulation's own (`base`), writing the modulated values into `state`.
    /// `state`'s structures and palette must be fresh from this step's
    /// generators: they are scaled and white-balanced in place.
    /// Rates (`surfaceMotion`, `cameraMotion`) are not applied here: the
    /// simulation integrates them into its clocks (see `rate(_:)`).
    func apply(base: EnvironmentState, to state: inout EnvironmentState) {
        state.evolutionSpeed = base.evolutionSpeed * (1 + self[.evolutionSpeed])
        state.deformationAmount = base.deformationAmount * (1 + self[.deformation])
        state.particleFlow = base.particleFlow * (1 + self[.particleFlow])
        state.particleBrightness = base.particleBrightness * (1 + self[.particleBrightness])
        state.exposure = base.exposure * (1 + self[.exposure])
        state.bloomStrength = base.bloomStrength * (1 + self[.bloom])
        state.warpAmount = base.warpAmount * (1 + self[.structureWarp])
        state.structureScale = base.structureScale * (1 + self[.expansion])
        state.colorTemperature = base.colorTemperature + self[.colorTemperature]
        state.cameraFloat = base.cameraFloat + self[.cameraFloat]
        state.camera.position += CameraFloat.offset(amplitude: state.cameraFloat, time: state.cameraTime)
        if state.structureScale != 1 {
            for index in state.structures.indices { state.structures[index].scale *= state.structureScale }
        }
        state.lighting.palette = ColorTemperature.apply(state.colorTemperature, to: state.lighting.palette)
    }
}

extension VisualTarget {
    /// Position in `allCases`, precomputed (evaluated every frame).
    var index: Int { Self.indices[self] ?? 0 }
    private static let indices: [VisualTarget: Int] =
        Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($1, $0) })
}

/// Turns smoothed audio features into gradual visual adaptation (spec §4.3,
/// §4.4 layer A).
///
/// - Each route has its own attack/release envelope, so different visual
///   properties move at different speeds.
/// - A presence envelope scales everything: the world eases into listening
///   when music starts and eases back to its own behaviour when it stops,
///   so the environment never snaps between "reactive" and "idle".
/// - Offsets are summed per target and clamped to the target's range.
///
/// Pure and deterministic: the same feature sequence and time steps give
/// the same output. Time is wall-clock seconds, independent of the world's
/// evolution speed (which the engine itself modulates).
struct BehaviorEngine: Sendable {
    private(set) var configuration: MappingConfiguration
    private var routeEnvelopes: [EnvelopeFollower]
    private var presence: EnvelopeFollower
    private(set) var output = BehaviorOutput.neutral

    init(configuration: MappingConfiguration = .standard) {
        self.configuration = configuration
        routeEnvelopes = configuration.routes.map { EnvelopeFollower(attack: $0.attack, release: $0.release) }
        presence = EnvelopeFollower(attack: configuration.presenceAttack, release: configuration.presenceRelease)
    }

    /// Advances by `dt` seconds. `features` is nil when audio analysis is
    /// off or capture is not running: the world then eases back to neutral.
    @discardableResult
    mutating func update(features: AudioFeatures?, dt: Double) -> BehaviorOutput {
        guard dt > 0 else { return output }
        let listening = features.map { !$0.isSilent } ?? false
        let presenceLevel = presence.update(listening ? 1 : 0, dt: dt)
        let sensitivity = max(configuration.sensitivity, 0)

        var next = BehaviorOutput()
        next.presence = presenceLevel
        for (index, route) in configuration.routes.enumerated() {
            // With no audio, each route's envelope releases toward zero.
            let shaped = features.map { route.curve(route.source.value(in: $0)) } ?? 0
            let level = routeEnvelopes[index].update(shaped, dt: dt)
            next[route.target] += level * route.amount * sensitivity * presenceLevel
        }
        for target in VisualTarget.allCases {
            let range = target.range
            next[target] = min(max(next[target], range.lowerBound), range.upperBound)
        }
        output = next
        return next
    }

    /// Replaces the mapping, keeping the current presence so the world does
    /// not jump. Route envelopes restart from zero and rise at their attack.
    mutating func setConfiguration(_ configuration: MappingConfiguration) {
        self.configuration = configuration
        routeEnvelopes = configuration.routes.map { EnvelopeFollower(attack: $0.attack, release: $0.release) }
        presence.attack = configuration.presenceAttack
        presence.release = configuration.presenceRelease
    }
}
