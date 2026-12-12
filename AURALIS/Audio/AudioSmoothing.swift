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

/// Detects hits in one band (5.1b): a hit is the band's level jumping
/// above its own recent baseline (`baselineTime`). Band levels are in
/// normalized decibels, so the jump does not depend on how loud the track
/// is. A hit sets the pulse to its strength, which follows the rise to its
/// peak and then decays (`decay`, ~0.12 s); a new hit needs the rise to settle first
/// and at least `refractory` seconds, so a held note or a bass line does
/// not keep the pulse up.
struct BandPulse: Sendable {
    /// Rise (normalized units, 60 dB = 1) below which nothing counts, and
    /// the rise above it that reads as a full-strength hit.
    var floor: Float = 0.03
    var scale: Float = 0.12
    var threshold: Float = 0.3
    var refractory: Double = 0.12
    var decay: Double = 0.12
    private var baseline: ExponentialSmoother
    private(set) var pulse: Float = 0
    private var sinceLast: Double = .infinity
    /// Strength of a hit detected on the latest update (shown or consumed),
    /// nil if none: the pattern predictor learns from every detection.
    private(set) var lastDetection: Float?
    /// On a hit: true until the rise settles below the threshold.
    private var rising = false
    /// Still climbing to the hit's peak (follows it only upward, so a level
    /// that steps up and stays does not hold the pulse).
    private var climbing = false
    private var lastStrength: Float = 0

    /// Starts the refractory time (used by `trigger`).
    mutating func sinceLastHitReset() { sinceLast = 0; rising = false; climbing = false }

    init(baselineTime: Double = 0.25) {
        baseline = ExponentialSmoother(timeConstant: baselineTime)
    }

    /// Returns true when a new hit fired this update.
    @discardableResult
    /// `allowHits` false: a hit is consumed without a pulse but still
    /// reported (`lastDetection`), e.g. one already shown by prediction.
    /// `isGenuine` false: a hit is consumed and not reported at all, e.g. a
    /// snare's body reaching the kick's bands (5.2 feedback).
    mutating func update(level: Float, dt: Double, allowHits: Bool = true, isGenuine: Bool = true) -> Bool {
        lastDetection = nil
        guard dt > 0, level.isFinite else { return false }
        sinceLast += dt
        if decay > 0 { pulse *= Float(exp(-dt / decay)) }
        let rise = level - baseline.value
        baseline.update(level, dt: dt)
        let strength = min(max((rise - floor) / scale, 0), 1)
        defer { lastStrength = strength }
        if rising {
            // Still on the same hit: follow it to its peak, then let it decay.
            if climbing && strength > lastStrength { pulse = max(pulse, strength) } else { climbing = false }
            if strength < threshold { rising = false }
            return false
        }
        guard strength >= threshold, sinceLast >= refractory else { return false }
        guard isGenuine else {
            rising = true
            climbing = false
            return false
        }
        lastDetection = strength
        guard allowHits else {
            // A hit already shown another way (a predicted beat): consume it
            // without a pulse, so its tail cannot fire later.
            rising = true
            climbing = false
            return false
        }
        pulse = max(pulse, strength)
        sinceLast = 0
        rising = true
        climbing = true
        return true
    }
}

extension BandPulse {
    /// Fires a hit now (a predicted beat), regardless of the level.
    mutating func trigger(strength: Float) {
        pulse = max(pulse, min(max(strength, 0), 1))
        sinceLastHitReset()
    }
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
    /// Kick (sub-bass and bass) and snare (mid and high-mid) hits (5.1b).
    var kickPulse = BandPulse()
    var snarePulse = BandPulse()
    /// Hi-hats (high band): short, so a quicker decay (5.1c).
    var hatPulse: BandPulse = {
        var pulse = BandPulse(baselineTime: 0.15)
        pulse.decay = 0.08
        pulse.refractory = 0.06
        return pulse
    }()
    var voice = EnvelopeFollower(attack: 0.15, release: 0.6)
    var tonalX = ExponentialSmoother(timeConstant: 0.4)
    var tonalY = ExponentialSmoother(timeConstant: 0.4)
    var harmonicChange = EnvelopeFollower(attack: 0.03, release: 0.5)
    /// Tempo and beat grid (5.1c): while it is locked, kicks are shown at
    /// the predicted beat, `beatLead` seconds early, which covers the delay
    /// from capture to screen (restored from 4.3, where predicted kicks were
    /// the ones that felt on time).
    var beats = BeatTracker()
    var beatLead = 0.11
    /// Learned kick and snare patterns on the beat grid (5.1d).
    var kickPattern = HitPattern.kicks
    var snarePattern = HitPattern()
    private var predictedKicks = 0
    /// Previous raw low and mid levels, to tell a kick (the low bands jump
    /// most) from a snare or tom whose body also reaches the bass band.
    private var previousLow: Float = 0
    private var previousMid: Float = 0
    private var previousSub: Float = 0
    private var previousBass: Float = 0
    private var detectedKicks = 0
    private var predictedSnares = 0
    private var detectedSnares = 0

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
        // Raw (unsmoothed) band levels: the smoothing above would blunt the
        // attack the detectors look for.
        // Kicks and snares: while the beat grid is locked, slots of the bar
        // that reliably hold a hit are shown `beatLead` early (HitPattern);
        // a detected hit in a slot already shown is consumed. Everything
        // else is shown when detected.
        _ = beats.process(raw)
        // No predictions into silence (a song that has stopped).
        let grid = raw.isSilent ? nil : beats.grid
        let low = (raw.bands.subBass + raw.bands.bass) / 2
        let mid = (raw.bands.mid + raw.bands.highMid) / 2
        // A kick: the low bands jump more than the mids (not a snare), and
        // the sub-bass (20–60 Hz, where a kick's weight sits) jumps at least
        // half as much as the bass band (not a tom or a snare's body, which
        // stay above ~100 Hz).
        let subRise = raw.bands.subBass - previousSub, bassRise = raw.bands.bass - previousBass
        let kickLike = low - previousLow > mid - previousMid && subRise >= 0.5 * bassRise
        previousLow = low
        previousMid = mid
        previousSub = raw.bands.subBass
        previousBass = raw.bands.bass
        let (kicksShown, kicksPredicted) = Self.drum(&kickPulse, &kickPattern, grid: grid, time: raw.time, dt: dt,
                                                     level: low, lead: beatLead, isGenuine: kickLike)
        let (snaresShown, snaresPredicted) = Self.drum(&snarePulse, &snarePattern, grid: grid, time: raw.time, dt: dt,
                                                       level: mid, lead: beatLead)
        if kicksShown { detectedKicks += 1 }
        if kicksPredicted { predictedKicks += 1 }
        if snaresShown { detectedSnares += 1 }
        if snaresPredicted { predictedSnares += 1 }
        out.beatBPM = Float(beats.bpm ?? 0)
        out.beatConfidence = beats.confidence
        out.beatLocked = beats.isLocked
        out.predictedKicks = predictedKicks
        out.detectedKicks = detectedKicks
        out.predictedSnares = predictedSnares
        out.detectedSnares = detectedSnares
        hatPulse.update(level: raw.bands.high, dt: dt)
        out.kick = kickPulse.pulse
        out.snare = snarePulse.pulse
        out.hat = hatPulse.pulse
        out.voice = voice.update(raw.isSilent ? 0 : raw.voice, dt: dt)
        if !raw.isSilent {
            tonalX.update(raw.tonalVector.x, dt: dt)
            tonalY.update(raw.tonalVector.y, dt: dt)
        }
        out.tonalVector = SIMD2(tonalX.value, tonalY.value)
        out.harmonicChange = harmonicChange.update(raw.isSilent ? 0 : raw.harmonicChange, dt: dt)
        smoothed = out
        return out
    }

    mutating func reset() { self = AudioSmoothing() }

    /// One drum for one frame: learn, predict, detect. Returns whether a
    /// detected hit was shown and whether a predicted one was.
    private static func drum(_ pulse: inout BandPulse, _ pattern: inout HitPattern, grid: BeatGrid?,
                             time: Double, dt: Double, level: Float, lead: Double,
                             isGenuine: Bool = true) -> (shown: Bool, predicted: Bool) {
        let predicted = grid.flatMap { pattern.advance(now: time, grid: $0, lead: lead) }
        let shown = pulse.update(level: level, dt: dt, allowHits: !pattern.covers(time, grid: grid),
                                 isGenuine: isGenuine)
        if let grid, let strength = pulse.lastDetection {
            pattern.record(hitAt: time, strength: strength, grid: grid)
        }
        if let predicted { pulse.trigger(strength: predicted) }
        return (shown, predicted != nil)
    }
}
