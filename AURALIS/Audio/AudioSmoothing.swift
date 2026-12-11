import Foundation

// Building blocks that turn jittery per-frame features into signals smooth
// enough to drive a slow procedural world (milestone 3.1, TD-018). All are
// frame-rate independent: they take the elapsed time `dt` and use
// exponential responses, so 21 ms and 33 ms updates give the same curve.

/// Exponential smoothing toward the input with one time constant.
struct ExponentialSmoother: Sendable {
    /// Seconds to cover 63% of a step.
    var timeConstant: Double
    private(set) var value: Float

    init(timeConstant: Double, initial: Float = 0) {
        self.timeConstant = timeConstant
        value = initial
    }

    @discardableResult
    mutating func update(_ input: Float, dt: Double) -> Float {
        guard dt > 0 else { return value }
        let blend = timeConstant > 0 ? Float(1 - exp(-dt / timeConstant)) : 1
        value += (input - value) * blend
        return value
    }

    mutating func reset(to newValue: Float = 0) { value = newValue }
}

/// Envelope follower with separate rise (attack) and fall (release) times:
/// responds quickly to increases and lets go slowly, which is how motion
/// driven by music should feel (inertia).
struct EnvelopeFollower: Sendable {
    var attack: Double
    var release: Double
    private(set) var value: Float

    init(attack: Double, release: Double, initial: Float = 0) {
        self.attack = attack
        self.release = release
        value = initial
    }

    @discardableResult
    mutating func update(_ input: Float, dt: Double) -> Float {
        guard dt > 0 else { return value }
        let constant = input > value ? attack : release
        let blend = constant > 0 ? Float(1 - exp(-dt / constant)) : 1
        value += (input - value) * blend
        return value
    }

    mutating func reset(to newValue: Float = 0) { value = newValue }
}

/// A configurable response curve: maps `input` from `lower…upper` onto 0…1,
/// clamps, then shapes it with an exponent (gamma < 1 lifts quiet values,
/// gamma > 1 suppresses them).
struct ResponseCurve: Equatable, Sendable {
    var lower: Float = 0
    var upper: Float = 1
    var gamma: Float = 1

    static let linear = ResponseCurve()

    func callAsFunction(_ input: Float) -> Float {
        guard upper > lower, input.isFinite else { return 0 }
        let unit = min(max((input - lower) / (upper - lower), 0), 1)
        return gamma == 1 ? unit : pow(unit, gamma)
    }
}

/// Turns onset strength into short, controlled pulses: a pulse fires when
/// the strength crosses `threshold`, never sooner than `refractory` after
/// the previous one, jumps to the strength and decays with `decay`. A
/// stream of onsets therefore cannot keep the pulse pinned at 1.
struct TransientDetector: Sendable {
    var threshold: Float = 0.5
    var refractory: Double = 0.25
    var decay: Double = 0.18
    private(set) var pulse: Float = 0
    private var sinceLast: Double = .infinity
    private var wasAbove = false

    init(threshold: Float = 0.5, refractory: Double = 0.25, decay: Double = 0.18) {
        self.threshold = threshold
        self.refractory = refractory
        self.decay = decay
    }

    /// Returns true when a new transient fired this update.
    @discardableResult
    mutating func update(onsetStrength: Float, dt: Double) -> Bool {
        sinceLast += max(dt, 0)
        if dt > 0 && decay > 0 { pulse *= Float(exp(-dt / decay)) }
        let above = onsetStrength >= threshold
        defer { wasAbove = above }
        guard above, !wasAbove, sinceLast >= refractory else { return false }
        pulse = max(pulse, min(onsetStrength, 1))
        sinceLast = 0
        return true
    }

    mutating func reset() { pulse = 0; sinceLast = .infinity; wasAbove = false }
}

/// The default smoothing applied to analyzer frames: each feature gets an
/// envelope suited to how fast it is allowed to move, and onsets become
/// transient pulses. Phase 4's BehaviorEngine adds per-parameter response
/// on top; this layer only removes jitter.
struct AudioSmoothing: Sendable {
    /// Bands: quick to rise, slower to fall.
    var bandEnvelopes = [EnvelopeFollower](repeating: EnvelopeFollower(attack: 0.04, release: 0.30),
                                           count: FrequencyBands.count)
    var loudness = EnvelopeFollower(attack: 0.05, release: 0.40)
    var peak = EnvelopeFollower(attack: 0.0, release: 0.25)
    var brightness = ExponentialSmoother(timeConstant: 0.25)
    var flux = EnvelopeFollower(attack: 0.02, release: 0.15)
    var variation = ExponentialSmoother(timeConstant: 0.8)
    var dynamicRange = ExponentialSmoother(timeConstant: 1.0)
    var transients = TransientDetector()

    private(set) var smoothed = AudioFeatures.silent

    /// Feeds one raw frame (`dt` seconds after the previous one) and
    /// returns the smoothed features.
    @discardableResult
    mutating func update(_ raw: AudioFeatures, dt: Double) -> AudioFeatures {
        var out = raw
        var levels = raw.bands.values
        for index in levels.indices { levels[index] = bandEnvelopes[index].update(levels[index], dt: dt) }
        out.bands = FrequencyBands(levels)
        // Keep dB levels consistent with the smoothed normalized bands.
        out.bandLevels = out.bands.map {
            AudioFeatures.normalizedFloorDB + $0 * (AudioFeatures.ceilingDB - AudioFeatures.normalizedFloorDB)
        }
        let rms = loudness.update(raw.rms, dt: dt)
        out.rms = rms
        out.loudnessDB = AudioFeatures.decibels(power: rms * rms)
        out.peak = peak.update(raw.peak, dt: dt)
        // While silent the centroid is undefined: hold the last value.
        out.brightness = raw.isSilent ? brightness.value : brightness.update(raw.brightness, dt: dt)
        out.spectralCentroid = raw.isSilent ? smoothed.spectralCentroid : raw.spectralCentroid
        out.spectralFlux = flux.update(raw.spectralFlux, dt: dt)
        out.energyVariation = variation.update(raw.energyVariation, dt: dt)
        out.dynamicRange = dynamicRange.update(raw.dynamicRange, dt: dt)
        transients.update(onsetStrength: raw.onsetStrength, dt: dt)
        out.transient = transients.pulse
        smoothed = out
        return out
    }

    mutating func reset() { self = AudioSmoothing() }
}
