import Foundation
import simd

// Music-to-visual mapping as data (milestone 4.1, TD-020). A mapping is a
// list of routes: "this audio signal, shaped by this curve, nudges that
// visual parameter by this much, rising and falling at these speeds". The
// BehaviorEngine evaluates the routes; nothing here knows about Metal.

/// An audio-derived input, normalized to roughly 0…1.
enum AudioSignal: String, Codable, CaseIterable, Sendable {
    case subBass, bass, lowMid, mid, highMid, high
    /// Loudness in dBFS (the curve decides the useful range).
    case loudness
    /// Spectral centroid on a log scale, 0…1.
    case brightness
    /// Spectral flux: how much the spectrum is changing.
    case flux
    /// Energy variation: how much loudness is moving over the last seconds.
    case energyVariation
    /// Hit pulses (5.1b): kick drum (low bands) and snare/clap (mid bands),
    /// 0…1, jumping on each hit and decaying in ~0.15 s.
    case kick, snare
    /// Hi-hat pulse (5.1c), an event like kick and snare.
    case hat
    /// Musical content (5.1c): voice-range tonal energy, how clearly one
    /// harmonic centre dominates, and chord/note changes.
    case voice, tonality, harmonicChange

    /// Event signals are already 0…1 pulses: they are used as they are,
    /// not relative to their recent range (which would turn the gaps
    /// between hits into a steady offset), and their routes are not slowed
    /// by the reactivity setting.
    var isEvent: Bool { self == .kick || self == .snare || self == .hat }

    /// Smallest spread the adaptive normalizer assumes (signal units), so
    /// a nearly steady signal is not blown up into full swings (4.4).
    var minimumSpread: Float {
        switch self {
        case .loudness: 2.0
        case .subBass, .bass, .lowMid, .mid, .highMid, .high: 0.04
        case .brightness, .energyVariation: 0.03
        case .flux: 0.02
        case .kick, .snare, .hat: 0.05
        case .voice: 0.04
        case .tonality, .harmonicChange: 0.03
        }
    }

    func value(in features: AudioFeatures) -> Float {
        switch self {
        case .subBass: features.bands.subBass
        case .bass: features.bands.bass
        case .lowMid: features.bands.lowMid
        case .mid: features.bands.mid
        case .highMid: features.bands.highMid
        case .high: features.bands.high
        case .loudness: features.loudnessDB
        case .brightness: features.brightness
        case .flux: features.spectralFlux
        case .energyVariation: features.energyVariation
        case .kick: features.kick
        case .snare: features.snare
        case .hat: features.hat
        case .voice: features.voice
        case .tonality: min(simd_length(features.tonalVector), 1)
        case .harmonicChange: features.harmonicChange
        }
    }
}

/// A visual parameter the BehaviorEngine may modulate. Most are applied as a
/// relative offset to the value the autonomous simulation chose:
/// `final = base × (1 + offset)`, with the offset clamped to `range`, so
/// audio bends the world's own behaviour and can never replace it. Rates
/// (surface motion, camera motion) scale how fast a clock advances, so a
/// change of speed never makes anything jump. Colour temperature is
/// additive (`isAdditive`).
enum VisualTarget: String, Codable, CaseIterable, Sendable {
    /// How fast world time runs: drift, life cycles, lighting moods.
    case evolutionSpeed
    /// Strength of the organic surface deformation.
    case deformation
    /// Particle flow speed.
    case particleFlow
    /// Particle light.
    case particleBrightness
    /// Exposure before tone mapping (overall intensity).
    case exposure
    /// Bloom strength (glow around highlights).
    case bloom
    /// Large-scale domain warp: the forms flow and twist more (4.2).
    case structureWarp
    /// Size of every structure: expansion and contraction (4.2).
    case expansion
    /// Speed of the fine surface drift (4.2).
    case surfaceMotion
    /// White balance of lights and atmosphere: + cooler, − warmer (4.2).
    case colorTemperature
    /// Speed of the autonomous camera's drift (4.2).
    case cameraMotion
    /// Amplitude of a gentle camera float (4.2). Speeding up the drift
    /// alone proved imperceptible live: the drift is too slow to compare.
    case cameraFloat
    /// The camera moves briefly toward its subject (5.1b): 0…1 of
    /// `CameraPunch.maximumFraction`. Driven by kicks.
    case cameraPunch
    /// Organism changes (5.1c), all amounts 0…1 added to a neutral 0 (see
    /// `OrganismState`): the body twists about its vertical axis,
    /// stretches, ripples, folds into ridges, grows its lobes outward, and
    /// lights up from inside.
    case twist, stretch, ripple, ridges, growth, innerLight

    /// Whether the offset is added to the base value instead of scaling it.
    var isAdditive: Bool {
        switch self {
        case .colorTemperature, .cameraFloat, .cameraPunch,
             .twist, .stretch, .ripple, .ridges, .growth, .innerLight: true
        default: false
        }
    }

    /// Allowed offsets. Modest so the environment adapts to the music rather
    /// than being driven by it; widened in 4.4 (light, glow, deformation,
    /// particles) after the response proved too subtle live, and for light
    /// and glow again in 5.1b so hits stand out above the slow response.
    var range: ClosedRange<Float> {
        switch self {
        case .evolutionSpeed: -0.1...0.35
        case .deformation: -0.3...1.3
        case .particleFlow: -0.3...2.0
        case .particleBrightness: -0.3...1.0
        case .exposure: -0.15...0.6
        case .bloom: -0.3...1.5
        // Above ~+0.45 the warped surface outruns the marcher's safety
        // factor and the bounding sphere; keep well inside.
        case .structureWarp: -0.1...0.4
        case .expansion: -0.03...0.12
        case .surfaceMotion: -0.2...2.0
        case .colorTemperature: -0.6...0.6
        // Faster camera drift stays gentle: at most +60%.
        case .cameraMotion: -0.2...0.6
        // An amplitude (0…1 of `CameraFloat.maximumOffset`), not a factor.
        case .cameraFloat: 0...1
        case .cameraPunch: 0...1
        case .twist, .ripple, .ridges: 0...1
        case .stretch: -0.3...1
        case .growth: -0.3...1
        case .innerLight: 0...1.5
        }
    }
}

/// One mapping from a signal to a target.
struct MappingRoute: Codable, Equatable, Sendable {
    var source: AudioSignal
    var target: VisualTarget
    /// Shapes the raw signal into 0…1 (range and exponent).
    var curve: ResponseCurve
    /// Offset contributed at full signal (may be negative).
    var amount: Float
    /// Seconds to rise and to fall (63%): large structures slow, particles fast.
    var attack: Double
    var release: Double
}

/// A complete, configurable mapping.
struct MappingConfiguration: Codable, Equatable, Sendable {
    var routes: [MappingRoute]
    /// Global audio sensitivity: scales every route's amount (0 = no influence).
    var sensitivity: Float = 1
    /// How quickly the world starts listening once music plays, and how
    /// slowly it lets go after the music stops (seconds).
    var presenceAttack: Double = 1.0
    var presenceRelease: Double = 6.0
    /// Adaptive normalization (4.4): share of each route's input that is
    /// the signal relative to its own recent range rather than its absolute
    /// level. 0 = absolute only (loud masters pin routes at full, quiet
    /// tracks barely move them); 1 = relative only (every track looks
    /// equally intense). 0.5 keeps both the track's overall level and its
    /// dynamics.
    /// 0.7: live, 0.5 made the song's own dynamics too subtle to notice.
    var adaptation: Float = 0.7
    /// Seconds of history the normalizer adapts over (10: a chorus or a
    /// breakdown stands out against the passage before it).
    var adaptationTime: Double = 10
    /// Offsets ease into their limits from this fraction of the range on
    /// (4.4), instead of stopping flat at a hard clamp.
    var saturationKnee: Float = 0.7

    /// Starting hypotheses (spec §4.3), at the speeds §4.2 asks for:
    /// large-scale geometry slow, lighting moderate, particles quick.
    /// 5.1b: shape, light, colour and camera routes respond 2–3× faster
    /// than in 4.4 (they felt late live), and a hit layer follows kicks and
    /// snares. Particles are unchanged.
    static let standard = MappingConfiguration(routes: [
        // Sub-bass: large-scale structural deformation, the slowest response.
        MappingRoute(source: .subBass, target: .structureWarp,
                     curve: ResponseCurve(lower: 0.15, upper: 0.85, gamma: 1.3), amount: 0.35, attack: 1.2, release: 3.0),
        // Bass and sub-bass deepen the surface deformation, slowly.
        MappingRoute(source: .subBass, target: .deformation,
                     curve: ResponseCurve(lower: 0.1, upper: 0.8, gamma: 1.2), amount: 0.45, attack: 0.5, release: 2.0),
        MappingRoute(source: .bass, target: .deformation,
                     curve: ResponseCurve(lower: 0.1, upper: 0.8, gamma: 1.2), amount: 0.45, attack: 0.4, release: 1.8),
        // Bass: the forms expand a little with sustained bass, and contract
        // back when it thins (phrases, not beats).
        MappingRoute(source: .bass, target: .expansion,
                     curve: ResponseCurve(lower: 0.15, upper: 0.9, gamma: 1.2), amount: 0.06, attack: 0.4, release: 1.5),
        // Mids move the surface.
        MappingRoute(source: .mid, target: .surfaceMotion,
                     curve: ResponseCurve(lower: 0.1, upper: 0.7, gamma: 1.0), amount: 1.2, attack: 0.25, release: 1.0),
        MappingRoute(source: .lowMid, target: .surfaceMotion,
                     curve: ResponseCurve(lower: 0.1, upper: 0.7, gamma: 1.0), amount: 0.5, attack: 0.3, release: 1.0),
        // Colour temperature: a bright spectrum cools the light, heavy bass
        // warms it. Slow, so it reads as the mood of the passage.
        MappingRoute(source: .brightness, target: .colorTemperature,
                     curve: ResponseCurve(lower: 0.35, upper: 0.75, gamma: 1.0), amount: 0.5, attack: 0.8, release: 2.5),
        MappingRoute(source: .bass, target: .colorTemperature,
                     curve: ResponseCurve(lower: 0.2, upper: 0.9, gamma: 1.0), amount: -0.35, attack: 0.8, release: 2.5),
        // Energetic music (loudness moving a lot) makes the camera drift a
        // little faster; loudness alone adds a touch.
        MappingRoute(source: .energyVariation, target: .cameraMotion,
                     curve: ResponseCurve(lower: 0.1, upper: 0.8, gamma: 1.0), amount: 0.4, attack: 1.2, release: 4.0),
        MappingRoute(source: .loudness, target: .cameraMotion,
                     curve: ResponseCurve(lower: -45, upper: -10, gamma: 1.0), amount: 0.2, attack: 1.5, release: 4.0),
        // The camera floats gently while music plays, more when it is loud
        // and moving. Fades in over seconds; never follows beats.
        MappingRoute(source: .loudness, target: .cameraFloat,
                     curve: ResponseCurve(lower: -45, upper: -12, gamma: 1.0), amount: 0.6, attack: 1.2, release: 3.0),
        MappingRoute(source: .energyVariation, target: .cameraFloat,
                     curve: ResponseCurve(lower: 0.1, upper: 0.6, gamma: 1.0), amount: 0.4, attack: 1.2, release: 3.0),
        // Overall loudness: a little more light and glow, moderately fast,
        // and a gently quicker world, very slowly.
        MappingRoute(source: .loudness, target: .exposure,
                     curve: ResponseCurve(lower: -50, upper: -10, gamma: 1.0), amount: 0.27, attack: 0.25, release: 1.2),
        MappingRoute(source: .loudness, target: .bloom,
                     curve: ResponseCurve(lower: -45, upper: -10, gamma: 1.3), amount: 0.63, attack: 0.2, release: 1.0),
        MappingRoute(source: .loudness, target: .evolutionSpeed,
                     curve: ResponseCurve(lower: -50, upper: -10, gamma: 1.0), amount: 0.25, attack: 4.0, release: 8.0),
        // Highs make the fine particle field busier and brighter, quickly.
        MappingRoute(source: .high, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 0.9), amount: 1.08, attack: 0.25, release: 1.2),
        MappingRoute(source: .highMid, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 1.0), amount: 0.54, attack: 0.3, release: 1.2),
        MappingRoute(source: .high, target: .particleBrightness,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 1.0), amount: 0.63, attack: 0.3, release: 1.5),
        // Spectral flux (how much the music is changing) adds visual activity.
        MappingRoute(source: .flux, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.6, gamma: 1.0), amount: 0.54, attack: 0.2, release: 1.0),
        // A bright spectrum lifts the light a touch.
        MappingRoute(source: .brightness, target: .exposure,
                     curve: ResponseCurve(lower: 0.3, upper: 0.8, gamma: 1.0), amount: 0.108, attack: 0.6, release: 1.5),
        // Hit layer (5.1b): each kick swells the forms, flashes the light and
        // pushes the camera in; each snare flashes the glow and cools the
        // colour for a moment. Instant attack; the detector's decay is the fall (the short release
        // only smooths 30 fps frames, so hits at 120 BPM stay separate).
        // The kick's "zoom" (camera push, swell, bulge) is kept very subtle
        // at the owner's request (5.2 feedback): 10% of the 5.1 amounts,
        // eased in over a frame and out over ~0.15 s.
        MappingRoute(source: .kick, target: .deformation,
                     curve: .linear, amount: 0.055, attack: 0.03, release: 0.15),
        MappingRoute(source: .kick, target: .expansion,
                     curve: .linear, amount: 0.005, attack: 0.03, release: 0.15),
        MappingRoute(source: .kick, target: .exposure,
                     curve: .linear, amount: 0.22, attack: 0, release: 0.06),
        MappingRoute(source: .kick, target: .bloom,
                     curve: .linear, amount: 0.5, attack: 0, release: 0.06),
        MappingRoute(source: .kick, target: .cameraPunch,
                     curve: .linear, amount: 0.1, attack: 0.03, release: 0.15),
        MappingRoute(source: .snare, target: .bloom,
                     curve: .linear, amount: 0.35, attack: 0, release: 0.06),
        MappingRoute(source: .snare, target: .exposure,
                     curve: .linear, amount: 0.1, attack: 0, release: 0.06),
        MappingRoute(source: .snare, target: .colorTemperature,
                     curve: .linear, amount: 0.3, attack: 0, release: 0.15),
        // Organism (5.1c), on two time scales. Moment to moment: hi-hats
        // make the skin shiver, chord changes crease it and flash the inner
        // light, the voice stretches the body upward and lights it from
        // inside, kicks pulse the inner light. Section to section: louder
        // passages (relative to the last ~10 s) and sustained voice grow the
        // lobes outward; melodic, clearly tonal passages twist and fold it.
        // Softer and slower to settle than the light hits: skin, not strobe.
        MappingRoute(source: .hat, target: .ripple,
                     curve: .linear, amount: 0.6, attack: 0.03, release: 0.25),
        MappingRoute(source: .highMid, target: .ripple,
                     curve: ResponseCurve(lower: 0.2, upper: 0.8, gamma: 1.0), amount: 0.25, attack: 0.3, release: 1.0),
        MappingRoute(source: .harmonicChange, target: .ridges,
                     curve: ResponseCurve(lower: 0.05, upper: 0.6, gamma: 1.0), amount: 0.8, attack: 0.05, release: 0.8),
        MappingRoute(source: .tonality, target: .ridges,
                     curve: ResponseCurve(lower: 0.1, upper: 0.6, gamma: 1.0), amount: 0.3, attack: 1.5, release: 3.0),
        MappingRoute(source: .harmonicChange, target: .innerLight,
                     curve: ResponseCurve(lower: 0.05, upper: 0.6, gamma: 1.0), amount: 0.6, attack: 0.03, release: 0.6),
        MappingRoute(source: .voice, target: .innerLight,
                     curve: ResponseCurve(lower: 0.05, upper: 0.5, gamma: 1.0), amount: 0.8, attack: 0.25, release: 1.2),
        MappingRoute(source: .kick, target: .innerLight,
                     curve: .linear, amount: 0.35, attack: 0, release: 0.06),
        MappingRoute(source: .voice, target: .stretch,
                     curve: ResponseCurve(lower: 0.05, upper: 0.5, gamma: 1.0), amount: 0.6, attack: 0.4, release: 1.5),
        MappingRoute(source: .tonality, target: .twist,
                     curve: ResponseCurve(lower: 0.1, upper: 0.6, gamma: 1.0), amount: 0.5, attack: 1.5, release: 3.0),
        MappingRoute(source: .harmonicChange, target: .twist,
                     curve: ResponseCurve(lower: 0.05, upper: 0.6, gamma: 1.0), amount: 0.35, attack: 0.3, release: 2.0),
        MappingRoute(source: .loudness, target: .growth,
                     curve: ResponseCurve(lower: -40, upper: -10, gamma: 1.2), amount: 0.7, attack: 2.0, release: 4.0),
        MappingRoute(source: .voice, target: .growth,
                     curve: ResponseCurve(lower: 0.05, upper: 0.5, gamma: 1.0), amount: 0.3, attack: 1.5, release: 4.0),
    ])
}

extension ResponseCurve: Codable {
    enum CodingKeys: String, CodingKey { case lower, upper, gamma }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        lower = try container.decodeIfPresent(Float.self, forKey: .lower) ?? 0
        upper = try container.decodeIfPresent(Float.self, forKey: .upper) ?? 1
        gamma = try container.decodeIfPresent(Float.self, forKey: .gamma) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lower, forKey: .lower)
        try container.encode(upper, forKey: .upper)
        try container.encode(gamma, forKey: .gamma)
    }
}
