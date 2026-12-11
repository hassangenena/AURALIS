import simd

/// White balance for the scene's lights and atmosphere (milestone 4.2).
///
/// `temperature` > 0 cools (more blue, less red), < 0 warms. The gains are
/// normalized to keep Rec. 709 luminance constant, so a shift changes the
/// colour of the light, not its brightness; exposure handles brightness.
/// Surface materials are left alone: the light on them changes, they do not.
enum ColorTemperature {
    /// Per-channel gain for a temperature in −1…1.
    static func gains(_ temperature: Float) -> SIMD3<Float> {
        let t = min(max(temperature, -1), 1)
        let raw = SIMD3<Float>(1 - 0.14 * t, 1 - 0.02 * t, 1 + 0.18 * t)
        let luminance = simd_dot(raw, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        return raw / luminance
    }

    /// The palette under a shifted white balance. Identity at 0.
    static func apply(_ temperature: Float, to palette: ScenePalette) -> ScenePalette {
        guard temperature != 0 else { return palette }
        let g = gains(temperature)
        var p = palette
        p.keyColor *= g
        p.fillColor *= g
        p.rimColor *= g
        p.skyLow *= g
        p.skyHigh *= g
        p.haze *= g
        p.halo *= g
        p.particleDeep *= g
        p.particlePale *= g
        return p
    }
}
