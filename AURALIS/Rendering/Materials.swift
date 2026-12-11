import simd

/// Turns the engine's lighting and material choices into GPU constants
/// (milestone 2.4, TD-014). The engine decides WHAT a surface is (a family and
/// a tint); this decides HOW it responds to light under the current palette.
enum Materials {
    /// The shading response of each family, independent of colour.
    struct Response: Equatable, Sendable {
        /// Multiplier on the palette's body colour.
        var albedoGain: Float
        /// Diffuse wrap 0…1: light bleeding past the terminator (softness).
        var wrap: Float
        /// Strength of back-light transmission through thin regions.
        var transmission: Float
        /// Strength of the iridescent fresnel sheen.
        var iridescence: Float
        var specularPower: Float
        var specularStrength: Float
        /// Velvet sheen at grazing angles.
        var sheen: Float
        /// Emission strength (0 = none), pulse rate (rad/s) and pattern frequency.
        var emission: Float
        var pulseRate: Float
        var patternScale: Float
        /// Glow of light passing through the silhouette (clear materials).
        var edgeGlow: Float = 0
    }

    static func response(for family: MaterialFamily) -> Response {
        switch family {
        case .pearl:
            // The Phase 2 look: these constants reproduce the original shader.
            Response(albedoGain: 1, wrap: 0.55, transmission: 0.35, iridescence: 0.55,
                     specularPower: 48, specularStrength: 0.45, sheen: 0,
                     emission: 0, pulseRate: 0, patternScale: 1)
        case .glass:
            Response(albedoGain: 0.25, wrap: 0.85, transmission: 1.0, iridescence: 0.9,
                     specularPower: 120, specularStrength: 0.8, sheen: 0,
                     emission: 0, pulseRate: 0, patternScale: 1, edgeGlow: 0.45)
        case .velvet:
            Response(albedoGain: 0.9, wrap: 0.05, transmission: 0.10, iridescence: 0.10,
                     specularPower: 14, specularStrength: 0.06, sheen: 0.5,
                     emission: 0, pulseRate: 0, patternScale: 1)
        case .luminous:
            Response(albedoGain: 0.8, wrap: 0.5, transmission: 0.35, iridescence: 0.35,
                     specularPower: 40, specularStrength: 0.3, sheen: 0,
                     emission: 0.8, pulseRate: 0.35, patternScale: 1.0)
        }
    }

    /// Concrete material for one structure under `palette`.
    static func surface(family: MaterialFamily, tint: Float, palette: ScenePalette) -> SurfaceMaterial {
        let r = response(for: family)
        let t = min(max(tint, 0), 1)
        let body = palette.bodyPrimary + (palette.bodySecondary - palette.bodyPrimary) * t
        // Shift the film phase with the tint so structures of one family still differ.
        let film = palette.filmPhase + SIMD3<Float>(repeating: 0.25 * t)
        return SurfaceMaterial(
            albedoWrap: SIMD4(body * r.albedoGain, r.wrap),
            transmission: SIMD4(palette.rimColor, r.transmission),
            film: SIMD4(film, r.iridescence),
            emission: SIMD4(palette.accent * r.emission, r.pulseRate),
            response: SIMD4(r.specularPower, r.specularStrength, r.sheen, r.patternScale),
            optics: SIMD4(r.edgeGlow, 0, 0, 0))
    }

    /// Henyey–Greenstein anisotropy of the fog: strongly forward-scattering,
    /// so the glow gathers around the key light's direction (and the shafts
    /// show there) instead of washing the whole frame.
    static let fogAnisotropy: Float = 0.72

    /// GPU lighting rig for `lighting`.
    static func sceneLighting(_ lighting: LightingState) -> SceneLighting {
        let p = lighting.palette
        return SceneLighting(keyDirection: simd_normalize(lighting.keyDirection), keyColor: p.keyColor,
                             fillColor: p.fillColor, rimColor: p.rimColor, skyLow: p.skyLow, skyHigh: p.skyHigh,
                             haze: p.haze, halo: p.halo, particleDeep: p.particleDeep, particlePale: p.particlePale,
                             atmosphere: SIMD4(p.fogDensity, p.scattering, Materials.fogAnisotropy, 0),
                             shadowCasters: (.zero, .zero, .zero))
    }
}
