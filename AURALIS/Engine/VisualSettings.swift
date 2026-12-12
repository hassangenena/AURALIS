import Foundation
import simd

/// The user's visual controls (spec §7, milestone 5.1). Every value is a
/// multiplier where 1 means "as the world makes it", applied after the
/// simulation and the BehaviorEngine, so the user scales the world's own
/// behaviour rather than replacing it.
struct VisualSettings: Codable, Equatable, Sendable {
    /// Master scale for deformation, light, particle light and the music's
    /// influence together.
    var overallIntensity: Double = 1
    /// Surface deformation and the large-scale warp.
    var deformation: Double = 1
    /// Share of the quality preset's particles that are simulated and drawn.
    var particleDensity: Double = 1
    /// How fast world time runs: drift, life cycles, lighting moods.
    var movementSpeed: Double = 1
    /// Exposure and glow.
    var lighting: Double = 1
    /// Colour saturation of lights, atmosphere and surfaces (0 = greyscale).
    var colorVariation: Double = 1
    /// Camera drift speed and float (0 = still camera).
    var cameraMovement: Double = 1
    /// How strongly music influences the world (0 = not at all).
    var audioSensitivity: Double = 1
    /// How quickly the world follows the music and how strongly kicks and
    /// snares register (5.1b): 0 = slow, no hits; 2 = fastest, strongest.
    var reactivity: Double = 1

    /// Visual systems that can be turned off.
    var particlesEnabled = true
    var glowEnabled = true
    var atmosphereEnabled = true

    static let standard = VisualSettings()

    /// Slider ranges, shared by the settings window and validation. Upper
    /// limits keep the raymarcher inside its safety margins (deformation)
    /// and the image out of saturation (lighting).
    static var ranges: [(path: WritableKeyPath<VisualSettings, Double>, range: ClosedRange<Double>)] {
        [
            (\.overallIntensity, 0.25...1.5),
            (\.deformation, 0...1.5),
            (\.particleDensity, 0.1...1),
            (\.movementSpeed, 0.25...2),
            (\.lighting, 0.5...1.5),
            (\.colorVariation, 0...1.5),
            (\.cameraMovement, 0...2),
            (\.audioSensitivity, 0...2),
            (\.reactivity, 0...2),
        ]
    }

    static func range(of path: WritableKeyPath<VisualSettings, Double>) -> ClosedRange<Double> {
        ranges.first { $0.path == path }?.range ?? 0...2
    }

    /// The same settings with every value inside its range (stored settings
    /// may come from an older build or be edited by hand).
    func clamped() -> VisualSettings {
        var copy = self
        for (path, range) in Self.ranges {
            let value = copy[keyPath: path]
            copy[keyPath: path] = value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : 1
        }
        return copy
    }

    /// Effective music sensitivity (overall intensity scales it too).
    var effectiveAudioSensitivity: Float { Float(audioSensitivity * overallIntensity) }

    /// Largest warp the raymarcher handles safely (see VisualTarget.range).
    static let maximumWarp: Float = 0.8

    /// Applies the controls to a state fresh from the simulation step.
    /// Speeds (`movementSpeed`, `cameraMovement`) are applied by the
    /// simulation to its clocks, not here.
    func apply(to state: inout EnvironmentState) {
        let overall = Float(overallIntensity)
        state.deformationAmount *= Float(deformation) * overall
        state.warpAmount = min(state.warpAmount * Float(deformation) * overall, Self.maximumWarp)
        let light = Float(lighting) * overall.squareRoot()
        state.exposure *= light
        state.bloomStrength *= glowEnabled ? light : 0
        state.particleBrightness *= overall
        state.particleDensity = particlesEnabled ? Float(particleDensity) : 0
        if !atmosphereEnabled {
            state.lighting.palette.fogDensity = 0
            state.lighting.palette.scattering = 0
        }
        if colorVariation != 1 {
            state.lighting.palette = Self.saturate(state.lighting.palette, by: Float(colorVariation))
            state.organism.innerColor = Self.saturate(state.organism.innerColor, by: Float(colorVariation))
        }
        // Organism changes follow the deformation control; its inner light
        // follows lighting (5.1c).
        let shape = Float(deformation) * overall
        state.organism.twist *= shape
        state.organism.stretch *= shape
        state.organism.ripple *= shape
        state.organism.ridges *= shape
        state.organism.growth *= shape
        state.organism.innerLight *= light * (glowEnabled ? 1 : 0.6)
    }

    /// Scales a colour's distance from its own luminance.
    static func saturate(_ c: SIMD3<Float>, by amount: Float) -> SIMD3<Float> {
        let luminance = simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
        return simd_max(SIMD3(repeating: luminance) + (c - SIMD3(repeating: luminance)) * amount, .zero)
    }

    /// Scales every palette colour's distance from its own luminance.
    static func saturate(_ palette: ScenePalette, by amount: Float) -> ScenePalette {
        func s(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let luminance = simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
            return simd_max(SIMD3(repeating: luminance) + (c - SIMD3(repeating: luminance)) * amount, .zero)
        }
        var p = palette
        p.keyColor = s(p.keyColor); p.fillColor = s(p.fillColor); p.rimColor = s(p.rimColor)
        p.skyLow = s(p.skyLow); p.skyHigh = s(p.skyHigh); p.haze = s(p.haze); p.halo = s(p.halo)
        p.particleDeep = s(p.particleDeep); p.particlePale = s(p.particlePale)
        p.bodyPrimary = s(p.bodyPrimary); p.bodySecondary = s(p.bodySecondary); p.accent = s(p.accent)
        return p
    }
}

extension VisualSettings {
    // Tolerant decoding, as above: new controls added later keep defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VisualSettings.standard
        overallIntensity = try c.decodeIfPresent(Double.self, forKey: .overallIntensity) ?? d.overallIntensity
        deformation = try c.decodeIfPresent(Double.self, forKey: .deformation) ?? d.deformation
        particleDensity = try c.decodeIfPresent(Double.self, forKey: .particleDensity) ?? d.particleDensity
        movementSpeed = try c.decodeIfPresent(Double.self, forKey: .movementSpeed) ?? d.movementSpeed
        lighting = try c.decodeIfPresent(Double.self, forKey: .lighting) ?? d.lighting
        colorVariation = try c.decodeIfPresent(Double.self, forKey: .colorVariation) ?? d.colorVariation
        cameraMovement = try c.decodeIfPresent(Double.self, forKey: .cameraMovement) ?? d.cameraMovement
        audioSensitivity = try c.decodeIfPresent(Double.self, forKey: .audioSensitivity) ?? d.audioSensitivity
        reactivity = try c.decodeIfPresent(Double.self, forKey: .reactivity) ?? d.reactivity
        particlesEnabled = try c.decodeIfPresent(Bool.self, forKey: .particlesEnabled) ?? d.particlesEnabled
        glowEnabled = try c.decodeIfPresent(Bool.self, forKey: .glowEnabled) ?? d.glowEnabled
        atmosphereEnabled = try c.decodeIfPresent(Bool.self, forKey: .atmosphereEnabled) ?? d.atmosphereEnabled
    }
}
