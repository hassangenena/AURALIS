import Foundation
import simd

/// Per-target offsets the BehaviorEngine produces (milestone 4.1, TD-020).
/// Zero everywhere means "the world as the simulation made it".
struct BehaviorOutput: Equatable, Sendable {
    private(set) var offsets = [Float](repeating: 0, count: VisualTarget.allCases.count)
    /// 0…1: how much the world is currently listening (rises while music
    /// plays, fades after it stops).
    var presence: Float = 0
    /// Where each signal (`AudioSignal.allCases` order) sits in its recent
    /// range, 0…1 (diagnostics, 4.4).
    var signalLevels = [Float](repeating: 0.5, count: AudioSignal.allCases.count)
    /// The music's harmonic centre on the circle of fifths (smoothed,
    /// 5.1c): the direction picks the inner light's hue, the length how
    /// clearly (0 = no clear centre: the palette's own accent).
    var harmonicCentre = SIMD2<Float>(0, 0)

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
        state.cameraPunch = self[.cameraPunch]
        state.camera.position += CameraPunch.offset(amount: state.cameraPunch, camera: state.camera)
        if state.structureScale != 1 {
            for index in state.structures.indices { state.structures[index].scale *= state.structureScale }
        }
        state.lighting.palette = ColorTemperature.apply(state.colorTemperature, to: state.lighting.palette)
        state.organism = OrganismState(
            twist: self[.twist], stretch: self[.stretch], ripple: self[.ripple], ridges: self[.ridges],
            growth: self[.growth], innerLight: self[.innerLight],
            innerColor: Self.innerColor(centre: harmonicCentre, accent: state.lighting.palette.accent))
    }

    /// Inner-light colour: a hue around the colour wheel for the harmonic
    /// centre, blended with the palette's accent by how clear the centre is,
    /// so the light stays in the world's palette when the harmony is vague.
    static func innerColor(centre: SIMD2<Float>, accent: SIMD3<Float>) -> SIMD3<Float> {
        let clarity = min(simd_length(centre) * 3, 1)
        guard clarity > 0 else { return accent }
        var hue = atan2(centre.y, centre.x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        // HSV(hue, 0.7, 1) → RGB.
        let k = SIMD3<Float>(5, 3, 1)
        var rgb = SIMD3<Float>(repeating: 0)
        for i in 0..<3 {
            let x = (k[i] + hue * 6).truncatingRemainder(dividingBy: 6)
            rgb[i] = 1 - 0.7 * max(min(min(x, 4 - x), 1), 0)
        }
        // Linear light, brightness matched to the accent.
        let target = max(simd_reduce_max(accent), 0.2)
        let hued = rgb * rgb * target
        return accent + (hued - accent) * (clarity * 0.8)
    }
}

extension VisualTarget {
    /// Position in `allCases`, precomputed (evaluated every frame).
    var index: Int { Self.indices[self] ?? 0 }
    private static let indices: [VisualTarget: Int] =
        Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($1, $0) })
}

extension AudioSignal {
    /// Position in `allCases`, precomputed.
    var index: Int { Self.indices[self] ?? 0 }
    private static let indices: [AudioSignal: Int] =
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
/// - Each route's input blends the signal's absolute level with its level
///   relative to its own last ~20 s (`adaptation`, 4.4).
/// - Offsets are summed per target and eased into the target's range
///   (soft limit from `saturationKnee`, 4.4).
///
/// Pure and deterministic: the same feature sequence and time steps give
/// the same output. Time is wall-clock seconds, independent of the world's
/// evolution speed (which the engine itself modulates).
/// Tracks a signal's recent mean and spread (exponential, `timeConstant`)
/// and reports where the current value sits within them, 0…1 (4.4).
/// ±1.5 spreads around the mean span the range. Fed only while music plays,
/// so silence does not drag the statistics down.
struct SignalNormalizer: Sendable {
    var timeConstant: Double
    var minimumSpread: Float
    private(set) var mean: Float = 0
    private var variance: Float = 0
    private var started = false

    init(timeConstant: Double, minimumSpread: Float) {
        self.timeConstant = timeConstant
        self.minimumSpread = minimumSpread
    }

    var spread: Float { max(variance.squareRoot(), minimumSpread) }

    func relative(_ value: Float) -> Float {
        guard started, value.isFinite else { return 0.5 }
        return min(max(0.5 + (value - mean) / (3 * spread), 0), 1)
    }

    mutating func update(_ value: Float, dt: Double) {
        guard value.isFinite else { return }
        guard started else {
            mean = value
            variance = 0
            started = true
            return
        }
        let blend = Float(1 - exp(-dt / max(timeConstant, 1e-3)))
        let deviation = value - mean
        mean += deviation * blend
        variance += (deviation * deviation - variance) * blend
    }
}

/// Soft limit: identity up to `knee` × the bound, then eases toward the
/// bound (tanh) without ever passing it (4.4).
func softClamp(_ value: Float, to range: ClosedRange<Float>, knee: Float) -> Float {
    func side(_ x: Float, _ bound: Float) -> Float {
        guard bound > 0 else { return 0 }
        let k = min(max(knee, 0), 1) * bound
        guard x > k else { return x }
        let room = bound - k
        return room > 0 ? k + room * tanh((x - k) / room) : bound
    }
    return value >= 0 ? side(value, range.upperBound) : -side(-value, -range.lowerBound)
}

/// A brief move of the camera toward its subject on a kick (5.1b). The
/// camera keeps its aim, so the view zooms in for a moment and settles
/// back with the route's release.
enum CameraPunch {
    /// Share of the distance to the target at full strength (~0.2 units at
    /// the usual ~5).
    static let maximumFraction: Float = 0.04

    static func offset(amount: Float, camera: CameraState) -> SIMD3<Float> {
        guard amount > 0 else { return .zero }
        return (camera.target - camera.position) * (min(amount, 1) * maximumFraction)
    }
}

struct BehaviorEngine: Sendable {
    private(set) var configuration: MappingConfiguration
    /// User setting (5.1b), 0…2, 1 = standard: how quickly the continuous
    /// routes follow the music (their times scale by 2^(1 − reactivity))
    /// and how strongly hits register (hit routes scale by reactivity).
    private(set) var reactivity: Float = 1
    private var routeEnvelopes: [EnvelopeFollower]
    private var presence: EnvelopeFollower
    private var normalizers: [SignalNormalizer]
    private var centreX = ExponentialSmoother(timeConstant: 0.8)
    private var centreY = ExponentialSmoother(timeConstant: 0.8)
    private(set) var output = BehaviorOutput.neutral

    init(configuration: MappingConfiguration = .standard) {
        self.configuration = configuration
        routeEnvelopes = configuration.routes.map { EnvelopeFollower(attack: $0.attack, release: $0.release) }
        presence = EnvelopeFollower(attack: configuration.presenceAttack, release: configuration.presenceRelease)
        normalizers = AudioSignal.allCases.map {
            SignalNormalizer(timeConstant: configuration.adaptationTime, minimumSpread: $0.minimumSpread)
        }
        applyReactivityTimes()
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
        // Where each signal sits in its own recent range (relative to the
        // statistics before this step).
        var relative = [Float](repeating: 0.5, count: normalizers.count)
        if let features, listening {
            for (index, signal) in AudioSignal.allCases.enumerated() {
                let value = signal.value(in: features)
                relative[index] = normalizers[index].relative(value)
                normalizers[index].update(value, dt: dt)
            }
        }
        next.signalLevels = relative
        // Harmonic centre: follows the music while it plays, fades to "no
        // clear centre" with presence when it stops.
        if let features, listening {
            centreX.update(features.tonalVector.x, dt: dt)
            centreY.update(features.tonalVector.y, dt: dt)
        } else {
            centreX.update(0, dt: dt)
            centreY.update(0, dt: dt)
        }
        next.harmonicCentre = SIMD2(centreX.value, centreY.value)
        let adaptation = min(max(configuration.adaptation, 0), 1)
        for (index, route) in configuration.routes.enumerated() {
            // With no audio, each route's envelope releases toward zero.
            let shaped = features.map { features -> Float in
                let absolute = route.curve(route.source.value(in: features))
                if route.source.isEvent { return absolute }
                let unit = relative[route.source.index]
                let adaptive = route.curve.gamma == 1 ? unit : pow(unit, route.curve.gamma)
                return absolute + (adaptive - absolute) * adaptation
            } ?? 0
            let level = routeEnvelopes[index].update(shaped, dt: dt)
            let gain = route.source.isEvent ? max(reactivity, 0) : 1
            next[route.target] += level * route.amount * gain * sensitivity * presenceLevel
        }
        for target in VisualTarget.allCases {
            next[target] = softClamp(next[target], to: target.range, knee: configuration.saturationKnee)
        }
        output = next
        return next
    }

    /// Changes only the global sensitivity (user setting, 5.1); envelopes
    /// and learned ranges are kept, so the change eases in.
    mutating func setSensitivity(_ sensitivity: Float) {
        configuration.sensitivity = max(sensitivity, 0)
    }

    /// Changes the reactivity (user setting, 5.1b). Envelope values are
    /// kept, so only the speed of what follows changes.
    mutating func setReactivity(_ reactivity: Float) {
        self.reactivity = min(max(reactivity.isFinite ? reactivity : 1, 0), 2)
        applyReactivityTimes()
    }

    /// Scale for continuous routes' attack and release: 2× slower at
    /// reactivity 0, as set at 1, 2× faster at 2.
    static func timeScale(reactivity: Float) -> Double { Double(pow(2, 1 - reactivity)) }

    private mutating func applyReactivityTimes() {
        let scale = Self.timeScale(reactivity: reactivity)
        for (index, route) in configuration.routes.enumerated() {
            let factor = route.source.isEvent ? 1 : scale
            routeEnvelopes[index].attack = route.attack * factor
            routeEnvelopes[index].release = route.release * factor
        }
    }

    /// Replaces the mapping, keeping the current presence so the world does
    /// not jump. Route envelopes restart from zero and rise at their attack.
    mutating func setConfiguration(_ configuration: MappingConfiguration) {
        self.configuration = configuration
        routeEnvelopes = configuration.routes.map { EnvelopeFollower(attack: $0.attack, release: $0.release) }
        applyReactivityTimes()
        presence.attack = configuration.presenceAttack
        presence.release = configuration.presenceRelease
        for index in normalizers.indices { normalizers[index].timeConstant = configuration.adaptationTime }
    }
}
