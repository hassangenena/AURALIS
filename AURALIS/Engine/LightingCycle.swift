import Foundation
import simd

/// The colours of one palette mood, plus the lighting rig derived from it.
/// All colours are LINEAR light (the renderer outputs to an sRGB drawable).
struct ScenePalette: Equatable, Sendable {
    // Lights
    var keyColor: SIMD3<Float>
    var fillColor: SIMD3<Float>
    /// Light transmitted through thin regions (back-lighting).
    var rimColor: SIMD3<Float>

    // Atmosphere
    var skyLow: SIMD3<Float>
    var skyHigh: SIMD3<Float>
    var haze: SIMD3<Float>
    var halo: SIMD3<Float>

    // Particles: the two ends of the per-particle tint range.
    var particleDeep: SIMD3<Float>
    var particlePale: SIMD3<Float>

    // Surfaces
    /// Two body colours; each structure picks a point between them (its tint).
    var bodyPrimary: SIMD3<Float>
    var bodySecondary: SIMD3<Float>
    /// Thin-film phase offsets for the iridescent palette (per channel, 0…1).
    var filmPhase: SIMD3<Float>
    /// Emissive accent for luminous materials (HDR-ish, ≤ 1).
    var accent: SIMD3<Float>

    // Atmosphere (milestone 2.5)
    /// Mean fog density per world unit (before the slow "breathing").
    var fogDensity: Float = 0.065
    /// How strongly fog scatters the key light toward the camera.
    var scattering: Float = 0.004

    /// Component-wise linear blend of every colour.
    static func mix(_ a: ScenePalette, _ b: ScenePalette, _ t: Float) -> ScenePalette {
        func m(_ x: SIMD3<Float>, _ y: SIMD3<Float>) -> SIMD3<Float> { x + (y - x) * t }
        return ScenePalette(keyColor: m(a.keyColor, b.keyColor), fillColor: m(a.fillColor, b.fillColor),
                            rimColor: m(a.rimColor, b.rimColor), skyLow: m(a.skyLow, b.skyLow),
                            skyHigh: m(a.skyHigh, b.skyHigh), haze: m(a.haze, b.haze), halo: m(a.halo, b.halo),
                            particleDeep: m(a.particleDeep, b.particleDeep),
                            particlePale: m(a.particlePale, b.particlePale),
                            bodyPrimary: m(a.bodyPrimary, b.bodyPrimary),
                            bodySecondary: m(a.bodySecondary, b.bodySecondary),
                            filmPhase: m(a.filmPhase, b.filmPhase), accent: m(a.accent, b.accent),
                            fogDensity: a.fogDensity + (b.fogDensity - a.fogDensity) * t,
                            scattering: a.scattering + (b.scattering - a.scattering) * t)
    }

    /// Every colour of the palette, for validation.
    var allColors: [SIMD3<Float>] {
        [keyColor, fillColor, rimColor, skyLow, skyHigh, haze, halo, particleDeep, particlePale,
         bodyPrimary, bodySecondary, filmPhase, accent]
    }
}

/// The lighting of the world at one moment.
struct LightingState: Equatable, Sendable {
    /// Unit vector pointing toward the key light.
    var keyDirection: SIMD3<Float>
    var palette: ScenePalette

    /// The original Phase 2 look (mood "abyss"), key light fixed up and to the right.
    static let initial = LightingState(keyDirection: simd_normalize(SIMD3<Float>(0.55, 0.75, 0.35)),
                                       palette: LightingCycle.moods[0])
}

/// Slowly changing lighting rig and colour palette (milestone 2.4, TD-014).
///
/// Stateless like WorldGenerator: lighting is a pure function of
/// `(seed, time)`. The palette holds one mood for most of a segment, then
/// crossfades to the next over `crossfade` seconds; consecutive moods always
/// differ. The key light orbits the world slowly and bobs in elevation, so
/// shading and highlights shift over minutes rather than seconds.
struct LightingCycle: Sendable {
    let seed: UInt32

    /// Length of one palette segment (mood hold + crossfade), in seconds.
    static let segmentLength: Double = 420
    /// Crossfade at the end of each segment, in seconds.
    static let crossfade: Double = 110
    /// One full orbit of the key light around the world, in seconds.
    static let keyOrbitPeriod: Double = 1500
    /// Period of the key light's rise and fall, in seconds.
    static let keyElevationPeriod: Double = 940

    /// Period of the fog's slow thickening and thinning, in seconds.
    static let fogBreathPeriod: Double = 610

    func lighting(at time: Double) -> LightingState {
        var palette = palette(at: time)
        palette.fogDensity *= fogBreath(at: time)
        return LightingState(keyDirection: keyDirection(at: time), palette: palette)
    }

    /// Multiplier 0.8…1.2 on fog density: the atmosphere thickens and thins
    /// over ~10 minutes, independently of the palette mood.
    func fogBreath(at time: Double) -> Float {
        let phase = WorldGenerator.unit(seed, 0xA11CE, 5) * 2 * Double.pi
        return Float(1 + 0.2 * sin(2 * Double.pi * time / Self.fogBreathPeriod + phase))
    }

    /// Mood index active during segment `segment` (may be negative).
    /// A step coprime to the mood count walks through every mood before
    /// repeating and never repeats a mood twice in a row.
    func moodIndex(segment: Int) -> Int {
        let count = Self.moods.count
        let step = 1 + Int(WorldGenerator.unit(seed, 0xA11CE, 1) * Double(count - 1))   // 1…count-1
        let start = Int(WorldGenerator.unit(seed, 0xA11CE, 2) * Double(count))
        let raw = (start + segment * step) % count
        return raw < 0 ? raw + count : raw
    }

    func palette(at time: Double) -> ScenePalette {
        // A per-session phase so launches do not all begin on a segment boundary.
        let shifted = time + WorldGenerator.unit(seed, 0xA11CE, 3) * Self.segmentLength
        let segment = Int(floor(shifted / Self.segmentLength))
        let within = shifted - Double(segment) * Self.segmentLength
        let current = Self.moods[moodIndex(segment: segment)]
        let fadeStart = Self.segmentLength - Self.crossfade
        guard within > fadeStart else { return current }
        let next = Self.moods[moodIndex(segment: segment + 1)]
        let x = (within - fadeStart) / Self.crossfade
        return ScenePalette.mix(current, next, Float(x * x * (3 - 2 * x)))
    }

    func keyDirection(at time: Double) -> SIMD3<Float> {
        let phase = WorldGenerator.unit(seed, 0xA11CE, 4) * 2 * Double.pi
        let azimuth = 0.56 + phase + 2 * Double.pi * time / Self.keyOrbitPeriod
        // 0.62…1.02 rad: always well above the horizon, so the lit side reads
        // as "up" and the fill (from below) never competes with the key.
        let elevation = 0.82 + 0.20 * sin(2 * Double.pi * time / Self.keyElevationPeriod + phase)
        return SIMD3<Float>(Float(cos(elevation) * sin(azimuth)),
                            Float(sin(elevation)),
                            Float(cos(elevation) * cos(azimuth)))
    }

    // MARK: Moods

    /// The palette moods. All stay dark and low-saturation in the background,
    /// so the desktop remains calm; colour lives in sheen, rims and particles.
    /// Index 0 is the original Phase 2 look.
    static let moods: [ScenePalette] = [
        // 0 Abyss: deep ocean teal with a pale aqua sheen.
        ScenePalette(keyColor: SIMD3(1.00, 0.92, 0.85), fillColor: SIMD3(0.18, 0.30, 0.55),
                     rimColor: SIMD3(0.30, 0.55, 0.65),
                     skyLow: SIMD3(0.0010, 0.0014, 0.0035), skyHigh: SIMD3(0.0035, 0.0055, 0.0120),
                     haze: SIMD3(0.0020, 0.0035, 0.0060), halo: SIMD3(0.020, 0.045, 0.080),
                     particleDeep: SIMD3(0.20, 0.48, 0.62), particlePale: SIMD3(0.62, 0.80, 0.88),
                     bodyPrimary: SIMD3(0.05, 0.11, 0.16), bodySecondary: SIMD3(0.07, 0.08, 0.17),
                     filmPhase: SIMD3(0.00, 0.15, 0.30), accent: SIMD3(0.25, 0.80, 0.75),
                     fogDensity: 0.065, scattering: 0.004),
        // 1 Dusk: violet shadows, amber key, rose back-light.
        ScenePalette(keyColor: SIMD3(1.00, 0.80, 0.60), fillColor: SIMD3(0.30, 0.20, 0.52),
                     rimColor: SIMD3(0.62, 0.32, 0.48),
                     skyLow: SIMD3(0.0020, 0.0010, 0.0030), skyHigh: SIMD3(0.0065, 0.0035, 0.0090),
                     haze: SIMD3(0.0045, 0.0025, 0.0050), halo: SIMD3(0.060, 0.030, 0.065),
                     particleDeep: SIMD3(0.52, 0.32, 0.60), particlePale: SIMD3(0.92, 0.74, 0.64),
                     bodyPrimary: SIMD3(0.11, 0.06, 0.14), bodySecondary: SIMD3(0.15, 0.08, 0.07),
                     filmPhase: SIMD3(0.10, 0.30, 0.55), accent: SIMD3(1.00, 0.55, 0.28),
                     fogDensity: 0.072, scattering: 0.006),
        // 2 Grotto: bioluminescent greens under a pale cyan key.
        ScenePalette(keyColor: SIMD3(0.82, 0.95, 1.00), fillColor: SIMD3(0.10, 0.34, 0.28),
                     rimColor: SIMD3(0.24, 0.70, 0.45),
                     skyLow: SIMD3(0.0008, 0.0020, 0.0018), skyHigh: SIMD3(0.0025, 0.0068, 0.0060),
                     haze: SIMD3(0.0015, 0.0042, 0.0035), halo: SIMD3(0.015, 0.065, 0.048),
                     particleDeep: SIMD3(0.18, 0.60, 0.45), particlePale: SIMD3(0.70, 0.95, 0.80),
                     bodyPrimary: SIMD3(0.03, 0.10, 0.08), bodySecondary: SIMD3(0.04, 0.07, 0.12),
                     filmPhase: SIMD3(0.55, 0.10, 0.20), accent: SIMD3(0.35, 1.00, 0.55),
                     fogDensity: 0.075, scattering: 0.005),
        // 3 Ember: indigo dark with warm gold light.
        ScenePalette(keyColor: SIMD3(1.00, 0.72, 0.48), fillColor: SIMD3(0.10, 0.12, 0.40),
                     rimColor: SIMD3(0.80, 0.42, 0.20),
                     skyLow: SIMD3(0.0015, 0.0012, 0.0040), skyHigh: SIMD3(0.0045, 0.0030, 0.0100),
                     haze: SIMD3(0.0040, 0.0025, 0.0045), halo: SIMD3(0.065, 0.038, 0.030),
                     particleDeep: SIMD3(0.72, 0.42, 0.24), particlePale: SIMD3(0.95, 0.85, 0.66),
                     bodyPrimary: SIMD3(0.10, 0.06, 0.05), bodySecondary: SIMD3(0.04, 0.05, 0.13),
                     filmPhase: SIMD3(0.55, 0.35, 0.15), accent: SIMD3(1.00, 0.45, 0.15),
                     fogDensity: 0.060, scattering: 0.007),
        // 4 Glacier: silvery blue pearl under a white key.
        ScenePalette(keyColor: SIMD3(0.95, 0.97, 1.00), fillColor: SIMD3(0.32, 0.38, 0.58),
                     rimColor: SIMD3(0.52, 0.68, 0.88),
                     skyLow: SIMD3(0.0016, 0.0020, 0.0038), skyHigh: SIMD3(0.0055, 0.0072, 0.0120),
                     haze: SIMD3(0.0036, 0.0045, 0.0068), halo: SIMD3(0.036, 0.046, 0.075),
                     particleDeep: SIMD3(0.42, 0.52, 0.72), particlePale: SIMD3(0.85, 0.90, 0.98),
                     bodyPrimary: SIMD3(0.11, 0.13, 0.19), bodySecondary: SIMD3(0.14, 0.11, 0.17),
                     filmPhase: SIMD3(0.00, 0.33, 0.67), accent: SIMD3(0.55, 0.75, 1.00),
                     fogDensity: 0.075, scattering: 0.005),
    ]
}
