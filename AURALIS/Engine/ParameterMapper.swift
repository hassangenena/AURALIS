import Foundation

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
        }
    }
}

/// A visual parameter the BehaviorEngine may modulate. Each is applied as a
/// relative offset to the value the autonomous simulation chose:
/// `final = base × (1 + offset)`, with the offset clamped to `range`, so
/// audio bends the world's own behaviour and can never replace it.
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

    /// Allowed offsets. Kept modest on purpose: the environment should feel
    /// like it adapts to the music, not like it is driven by it.
    var range: ClosedRange<Float> {
        switch self {
        case .evolutionSpeed: -0.1...0.35
        case .deformation: -0.2...0.8
        case .particleFlow: -0.2...1.2
        case .particleBrightness: -0.2...0.6
        case .exposure: -0.1...0.25
        case .bloom: -0.2...0.6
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
    var presenceAttack: Double = 2.0
    var presenceRelease: Double = 6.0

    /// Starting hypotheses (spec §4.3), at the speeds §4.2 asks for:
    /// large-scale geometry slow, lighting moderate, particles quick.
    static let standard = MappingConfiguration(routes: [
        // Bass and sub-bass deepen the surface deformation, slowly.
        MappingRoute(source: .subBass, target: .deformation,
                     curve: ResponseCurve(lower: 0.1, upper: 0.8, gamma: 1.2), amount: 0.45, attack: 1.5, release: 4.0),
        MappingRoute(source: .bass, target: .deformation,
                     curve: ResponseCurve(lower: 0.1, upper: 0.8, gamma: 1.2), amount: 0.3, attack: 1.2, release: 3.5),
        // Overall loudness: a little more light and glow, moderately fast,
        // and a gently quicker world, very slowly.
        MappingRoute(source: .loudness, target: .exposure,
                     curve: ResponseCurve(lower: -50, upper: -10, gamma: 1.0), amount: 0.15, attack: 0.8, release: 2.5),
        MappingRoute(source: .loudness, target: .bloom,
                     curve: ResponseCurve(lower: -45, upper: -10, gamma: 1.3), amount: 0.35, attack: 0.6, release: 2.0),
        MappingRoute(source: .loudness, target: .evolutionSpeed,
                     curve: ResponseCurve(lower: -50, upper: -10, gamma: 1.0), amount: 0.25, attack: 4.0, release: 8.0),
        // Highs make the fine particle field busier and brighter, quickly.
        MappingRoute(source: .high, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 0.9), amount: 0.6, attack: 0.25, release: 1.2),
        MappingRoute(source: .highMid, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 1.0), amount: 0.3, attack: 0.3, release: 1.2),
        MappingRoute(source: .high, target: .particleBrightness,
                     curve: ResponseCurve(lower: 0.05, upper: 0.7, gamma: 1.0), amount: 0.35, attack: 0.3, release: 1.5),
        // Spectral flux (how much the music is changing) adds visual activity.
        MappingRoute(source: .flux, target: .particleFlow,
                     curve: ResponseCurve(lower: 0.05, upper: 0.6, gamma: 1.0), amount: 0.3, attack: 0.2, release: 1.0),
        // A bright spectrum lifts the light a touch.
        MappingRoute(source: .brightness, target: .exposure,
                     curve: ResponseCurve(lower: 0.3, upper: 0.8, gamma: 1.0), amount: 0.06, attack: 1.5, release: 3.0),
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
