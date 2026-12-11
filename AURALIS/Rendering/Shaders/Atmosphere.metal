// Atmosphere pass (milestone 2.5, TD-015): a noise-shaped fog volume lit by
// the sky and the key light, with soft shadow columns (light shafts) behind
// the nearest structures. Drawn as a second full-screen triangle in the scene
// pass: it reads the scene's colour and depth with framebuffer fetch (Apple
// silicon), so the fog adds no texture traffic and its registers stay out of
// the raymarch shader.

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Common.h"
#include "NoiseFields.h"
#include "Atmosphere.h"
using namespace metal;

// MARK: - Atmosphere (milestone 2.5, TD-015)

/// Fog drift in noise cells per second. Each component is a multiple of
/// 0.001, so over FrameRenderer.fogClockWrap (8000 s) the drift is a whole
/// number of texture periods and wrapping the clock is seamless.
constant float3 kFogWind = float3(0.020f, 0.003f, 0.012f);
/// World units → fog noise cells (one cell ≈ 8 units: banks, not wisps).
constant float kFogFrequency = 0.125f;
/// Rays beyond this distance see the sky through what is left of the fog.
constant float kFogFar = 60.0f;
/// Most samples per ray (rays that reach the sky). The integrand is smooth
/// (low-frequency density, soft shadows), so a few jittered samples suffice.
constant int kFogSamples = 8;
/// Fog span covered per sample for shorter rays (see integrateAtmosphere).
constant float kFogUnitsPerSample = 7.0f;
/// Samples farther than this from the camera skip the shadow test: the
/// casters sit within ~4 units of the origin and their columns end ~11 radii
/// (≤ ~16 units) behind them.
constant float kShadowReach = 30.0f;

/// Fog density at `p`: slowly drifting banks of mist, denser low down.
/// Normalised so its average is about the palette's mean density.
static float fogDensity(float3 p, constant FrameUniforms& u, texture3d<half> warpField) {
    float3 q = p * kFogFrequency + kFogWind * u.lighting.atmosphere.w + u.seed * 0.37f;
    float n = auralis_sampleWarpField(warpField, q).x;
    // Mostly thin air between distinct banks (mean ≈ 1).
    float bank = smoothstep(-0.25f, 0.55f, n);
    float banks = 0.2f + 2.0f * bank * bank;
    float height = clamp(exp(-p.y * 0.06f), 0.6f, 1.8f);
    return u.lighting.atmosphere.x * banks * height;
}

/// Shadow column of one caster: the soft cylinder behind it, away from the
/// light, starting at the body and fading out over ~10 radii.
constant float kShadowLength = 11.0f;   // in caster radii

/// True if the ray passes close enough to a caster's shadow column to be
/// darkened anywhere along it. Closest approach of the ray to the column's
/// axis segment; tested once per pixel, so the per-sample shadow work runs
/// only for the (few, screen-coherent) pixels that actually cross a column.
static bool rayCrossesShadow(float3 origin, float3 direction, float4 caster, float3 toLight) {
    float radius = caster.w;
    if (radius <= 1e-3f) { return false; }
    float3 axis = -toLight;
    float3 w0 = origin - caster.xyz;
    float b = dot(direction, axis);
    float d = dot(direction, w0);
    float e = dot(axis, w0);
    float denominator = max(1.0f - b * b, 1e-4f);
    float alongAxis = clamp((e - b * d) / denominator, 0.0f, kShadowLength * radius);
    float3 axisPoint = caster.xyz + axis * alongAxis;
    // Closest ray point to that axis point (ray parameter clamped to ≥ 0).
    float alongRay = max(dot(axisPoint - origin, direction), 0.0f);
    float distance2 = length_squared(origin + direction * alongRay - axisPoint);
    return distance2 < 1.44f * radius * radius;
}

/// Darkening of the key light at `p` by one caster's shadow column.
static float casterShadow(float3 p, float4 caster, float3 toLight) {
    float radius = caster.w;
    float3 offset = p - caster.xyz;
    float along = dot(offset, toLight);
    float behind = -along;
    float perpendicular2 = dot(offset, offset) - along * along;
    float umbra = 1.0f - smoothstep(0.3f * radius * radius, 1.44f * radius * radius, perpendicular2);
    umbra *= saturate(behind / radius) * saturate(1.0f - (behind - radius) / ((kShadowLength - 1.0f) * radius));
    return 1.0f - 0.85f * umbra;
}

/// Henyey–Greenstein phase, scaled so isotropic scattering is 1.
static float scatteringPhase(float cosTheta, float g) {
    float denominator = 1.0f + g * g - 2.0f * g * cosTheta;
    return (1.0f - g * g) / (denominator * sqrt(denominator));
}

/// Interleaved gradient noise (Jimenez 2014): a stable per-pixel offset in
/// [0, 1) that de-bands the fog samples. Fixed per pixel, so nothing shimmers.
static float interleavedGradientNoise(float2 pixel) {
    return fract(52.9829189f * fract(dot(pixel, float2(0.06711056f, 0.00583715f))));
}

struct AtmosphereResult {
    /// Light the fog adds along the ray.
    float3 inscattered;
    /// Fraction of the light behind the fog that gets through.
    float transmittance;
};

/// Integrates fog from kFogStart to `end` along the ray: per segment, the
/// energy-conserving solution for constant density (light × (1 − e^(−σΔt))).
/// The fog's ambient light is the sky colour in the ray's direction, so with
/// uniform density this reproduces the previous distance fog exactly; the
/// key-light term adds the glow toward the light and the shafts.
static AtmosphereResult integrateAtmosphere(float3 origin, float3 direction, float end, float3 sky, float2 pixel,
                                            constant FrameUniforms& u, texture3d<half> warpField) {
    AtmosphereResult result = { float3(0.0f), 1.0f };
    float span = min(end, kFogFar) - kFogStart;
    if (span <= 0.0f) { return result; }

    float3 toLight = u.lighting.keyDirection;
    // Scattered key light, tinted toward the palette's back-light colour so
    // the glow belongs to the mood instead of greying the frame.
    float3 keyScatter = mix(u.lighting.keyColor, u.lighting.rimColor, 0.45f) * u.lighting.atmosphere.y
                      * scatteringPhase(dot(direction, toLight), u.lighting.atmosphere.z);
    float jitter = interleavedGradientNoise(pixel);
    // Per-pixel culling of shadow casters (see rayCrossesShadow).
    constant float4* casters = u.lighting.shadowCasters;
    bool shadow0 = rayCrossesShadow(origin, direction, casters[0], toLight);
    bool shadow1 = rayCrossesShadow(origin, direction, casters[1], toLight);
    bool shadow2 = rayCrossesShadow(origin, direction, casters[2], toLight);
    bool anyShadow = shadow0 || shadow1 || shadow2;
    float3 mistGlow = u.lighting.haze * 1.2f + u.lighting.fillColor * 0.0015f;

    // Sample count follows the span (~1 per 7 units): a ray that meets the
    // anchor 2 units into the fog needs one sample, not eight. The anchor
    // covers much of the screen, so this is most of the pass's saving.
    int samples = clamp(int(ceil(span / kFogUnitsPerSample)), 1, kFogSamples);
    float inverseSamples = 1.0f / float(samples);

    // Quadratic spacing: short segments near the camera, where shafts and
    // banks are large on screen; long ones far away.
    float previous = kFogStart;
    for (int i = 0; i < samples; ++i) {
        float x1 = float(i + 1) * inverseSamples;
        float xs = (float(i) + jitter) * inverseSamples;
        float next = kFogStart + span * x1 * x1;
        float distance = kFogStart + span * xs * xs;
        float3 p = origin + direction * distance;
        float sigma = fogDensity(p, u, warpField);
        float absorbed = 1.0f - exp(-sigma * (next - previous));
        // Shadow columns end ~11 caster radii behind the casters, well within
        // kShadowReach of the camera, so far samples skip the test.
        float visibility = 1.0f;
        if (anyShadow && distance < kShadowReach) {
            if (shadow0) { visibility *= casterShadow(p, casters[0], toLight); }
            if (shadow1) { visibility *= casterShadow(p, casters[1], toLight); }
            if (shadow2) { visibility *= casterShadow(p, casters[2], toLight); }
        }
        // Ambient: the sky colour (so uniform fog matches the old look) plus a
        // faint glow of the mist itself, which is what makes banks visible
        // against the dark background.
        float3 light = sky + mistGlow + keyScatter * visibility;
        result.inscattered += result.transmittance * light * absorbed;
        result.transmittance *= 1.0f - absorbed;
        previous = next;
    }
    return result;
}

struct AtmosphereOut {
    half4 color [[color(0)]];
    float depth [[color(1)]];
};

fragment AtmosphereOut auralis_atmosphereFragment(FullscreenVertexOut in [[stage_in]],
                                                  half4 scene [[color(0)]],
                                                  float depth [[color(1)]],
                                                  constant FrameUniforms& u [[buffer(0)]],
                                                  texture3d<half> warpField [[texture(0)]]) {
    float3 rayDirection = auralis_viewRay(in.ndc, u);
    float3 sky = auralis_skyColor(rayDirection, u);
    bool hit = depth < kFarDepth;
    float3 base = hit ? float3(scene.rgb) : sky;
    AtmosphereResult fog = integrateAtmosphere(u.cameraPosition, rayDirection, hit ? depth : kFogFar,
                                               sky, in.position.xy, u, warpField);
    float3 color = base * fog.transmittance + fog.inscattered + u.lighting.halo * float(scene.a);

    AtmosphereOut out;
    out.color = half4(half3(color), 1.0h);
    out.depth = depth;
    return out;
}
