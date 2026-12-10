// The organism's signed distance field, shared by the scene raymarcher and the
// particle simulation (particles flow around the same surface that is drawn).

#ifndef AURALIS_ORGANISM_H
#define AURALIS_ORGANISM_H

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
#include "NoiseFields.h"
using namespace metal;

/// Radius of a sphere guaranteed to contain the whole organism. Rays that miss
/// it skip the march entirely, which keeps empty background pixels cheap.
constant float kOrganismBoundingRadius = 3.0f;

/// Signed distance from `p` to the organic body (see TECHNICAL_DECISIONS TD-003).
///
/// Two evaluation modes of the SAME function (TD-012):
///   kPrecise = false: noise from the baked 3D textures (fast; trilinear
///                     interpolation error ~0.006 world units). Used by the
///                     raymarch loop and particles, where only the distance
///                     VALUE matters.
///   kPrecise = true:  noise computed analytically from the same periodic
///                     functions the textures were baked from. Used for
///                     normals, whose finite differences would expose the
///                     textures' piecewise-linear interpolation as faceting.
///
/// The noise displacement makes this only an approximate (non-Lipschitz)
/// distance, so callers that march must under-step by a safety factor.
template <bool kPrecise>
inline float auralis_organismDistanceImpl(float3 p, constant FrameUniforms& u,
                                          texture3d<half> warpField, texture3d<half> detailField) {
    float t = u.time;
    float3 seedOffset = float3(u.seed, u.seed * 0.73f, u.seed * 1.31f);

    // 1. Domain warp: displace the sampling position by a slowly flowing
    //    vector noise field, so the form flows and twists rather than wobbles.
    float3 warpInput = p * 0.55f + seedOffset + float3(0.050f, -0.040f, 0.035f) * t;
    float3 warp = kPrecise ? auralis_valueNoise3Periodic(warpInput, kWarpFieldPeriod)
                           : auralis_sampleWarpField(warpField, warpInput);
    float3 q = p + 0.55f * warp;

    // 2. Body: a core plus four lobes on slow, mutually incommensurate orbits,
    //    smooth-union merged so lobes bud off and re-absorb continuously.
    float d = length(q) - 1.05f;
    for (int i = 0; i < 4; ++i) {
        float fi = float(i);
        float rate = 0.11f + 0.037f * fi;
        float3 center = float3(sin(t * rate + fi * 1.7f),
                               cos(t * rate * 1.31f + fi * 2.3f) * 0.8f,
                               sin(t * rate * 0.77f + fi * 4.1f)) * (1.0f + 0.18f * fi);
        float radius = 0.62f - 0.07f * fi + 0.08f * sin(t * 0.21f + fi);
        d = auralis_smin(d, length(q - center) - radius, 0.75f);
    }

    // 3. Fine surface detail. |detail| < kDetailBound, so far from the coarse
    //    surface it cannot matter: skip it and return a conservative bound.
    const float kDetailBound = 0.12f;
    if (d > kDetailBound * 2.0f) { return d - kDetailBound; }
    //    Two-octave fBm. A swizzle + offset decorrelates the second octave
    //    (a rotation, as in auralis_fbm, would break the texture's tiling).
    float3 octave1 = q * 1.9f + float3(0.0f, -0.07f * t, 0.0f) + seedOffset;
    float3 octave2 = octave1.yzx * 2.02f + float3(5.3f, 1.7f, 9.2f);
    float detail = kPrecise
        ? 0.5f * auralis_gradientNoisePeriodic(octave1, kDetailFieldPeriod)
          + 0.25f * auralis_gradientNoisePeriodic(octave2, kDetailFieldPeriod)
        : 0.5f * auralis_sampleDetailField(detailField, octave1)
          + 0.25f * auralis_sampleDetailField(detailField, octave2);
    d += u.deformation * 0.11f * detail;
    return d;
}

/// Fast distance (texture noise): marching, occlusion, particles.
inline float auralis_organismDistance(float3 p, constant FrameUniforms& u,
                                      texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_organismDistanceImpl<false>(p, u, warpField, detailField);
}

/// SDF gradient via the 4-tap tetrahedron method (4 evaluations, not 6).
/// kPrecise = true for shading (smooth normals); false is good enough for
/// particles, which only need a rough push-out direction.
template <bool kPrecise>
inline float3 auralis_organismNormalImpl(float3 p, constant FrameUniforms& u,
                                         texture3d<half> warpField, texture3d<half> detailField) {
    const float h = 0.0025f;
    const float2 k = float2(1.0f, -1.0f);
    return normalize(k.xyy * auralis_organismDistanceImpl<kPrecise>(p + k.xyy * h, u, warpField, detailField) +
                     k.yyx * auralis_organismDistanceImpl<kPrecise>(p + k.yyx * h, u, warpField, detailField) +
                     k.yxy * auralis_organismDistanceImpl<kPrecise>(p + k.yxy * h, u, warpField, detailField) +
                     k.xxx * auralis_organismDistanceImpl<kPrecise>(p + k.xxx * h, u, warpField, detailField));
}

/// Smooth shading normal (analytic noise).
inline float3 auralis_organismNormal(float3 p, constant FrameUniforms& u,
                                     texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_organismNormalImpl<true>(p, u, warpField, detailField);
}

/// Cheap approximate normal (texture noise) for the particle simulation.
inline float3 auralis_organismNormalFast(float3 p, constant FrameUniforms& u,
                                         texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_organismNormalImpl<false>(p, u, warpField, detailField);
}

#endif
