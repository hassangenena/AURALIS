// The organism's signed distance field, shared by the scene raymarcher and the
// particle simulation (particles flow around the same surface that is drawn).

#ifndef AURALIS_ORGANISM_H
#define AURALIS_ORGANISM_H

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
#include "NoiseFields.h"
using namespace metal;

/// Radius (local units) of a sphere guaranteed to contain one structure. Rays that miss
/// it skip the march entirely, which keeps empty background pixels cheap.
constant float kOrganismBoundingRadius = 3.0f;

/// Distance offset (local units) that fully hides a structure at presence 0.
/// The deepest interior point of the body is about −1.3 local units.
constant float kPresenceShift = 1.6f;

/// Signed distance from world point `p` to one structure (TD-003, TD-013).
///
/// The organism is modelled in a local frame (anchor: centre 0, scale 1) and
/// mapped to the structure's place and size; distances scale back to world
/// units. Presence < 1 shrinks the iso-surface so the form condenses out of
/// (or dissolves into) its deepest point instead of popping.
///
/// Two evaluation modes of the SAME function (TD-012):
///   kPrecise = false: noise from the baked 3D textures (fast). Used by the
///                     raymarch loop and particles, where only the distance
///                     VALUE matters.
///   kPrecise = true:  noise computed analytically from the same periodic
///                     functions the textures were baked from. Used for
///                     normals, whose finite differences would expose the
///                     textures' piecewise-linear interpolation as faceting.
///
/// The noise displacement makes this only an approximate (non-Lipschitz)
/// distance, so callers that march must under-step by a safety factor.
template <bool kPrecise, bool kSkipFarDetail = true>
inline float auralis_structureDistanceImpl(float3 p, constant StructureData& s, constant FrameUniforms& u,
                                           texture3d<half> warpField, texture3d<half> detailField) {
    float scale = s.centerScale.w;
    float presence = s.parameters.x;
    float structureSeed = s.parameters.y;
    float detailAmount = s.parameters.z;
    // Each structure lives on its own clock phase so forms never move in sync.
    float t = s.parameters.w;

    p = (p - s.centerScale.xyz) / scale;

    // 0. Music-driven form (5.1c): stretch along the vertical axis (volume
    //    roughly kept) and twist about it. Both distort distances a little
    //    (≤ ~25% at the limits); the marcher's under-step covers it, and the
    //    result is scaled by the stretch so it stays conservative.
    float stretch = clamp(u.organismShape.y, -0.3f, 1.0f) * 0.35f;
    float axial = 1.0f + stretch;
    float radial = rsqrt(axial);
    p = float3(p.x / radial, p.y / axial, p.z / radial);
    float twist = clamp(u.organismShape.x, 0.0f, 1.0f) * 0.22f;
    if (twist > 0.0f) {
        float angle = twist * p.y;
        float c = cos(angle), sn = sin(angle);
        p.xz = float2(c * p.x - sn * p.z, sn * p.x + c * p.z);
    }
    float formScale = min(radial, axial) * scale;
    float combinedSeed = u.seed + structureSeed;
    float3 seedOffset = float3(combinedSeed, combinedSeed * 0.73f, combinedSeed * 1.31f);

    // 1. Domain warp: displace the sampling position by a slowly flowing
    //    vector noise field, so the form flows and twists rather than wobbles.
    float3 warpInput = p * 0.55f + seedOffset + float3(0.050f, -0.040f, 0.035f) * t;
    float3 warp = kPrecise ? auralis_valueNoise3Periodic(warpInput, kWarpFieldPeriod)
                           : auralis_sampleWarpField(warpField, warpInput);
    float3 q = p + u.warpAmount * warp;

    // 2. Body: a core plus four lobes on slow, mutually incommensurate orbits
    //    (positions from FrameRenderer.organismLobes), smooth-union merged so
    //    lobes bud off and re-absorb continuously.
    float d = length(q) - 1.05f;
    for (int i = 0; i < 4; ++i) {
        d = auralis_smin(d, length(q - s.lobes[i].xyz) - s.lobes[i].w, 0.75f);
    }
    d += (1.0f - presence) * kPresenceShift;

    // 3. Fine surface detail. |detail| < kDetailBound, so far from the coarse
    //    surface it cannot matter to a MARCH: skip it and return a conservative
    //    bound. The bound is discontinuous at the threshold, so callers that
    //    use the distance as a smooth VALUE (ambient occlusion) disable the
    //    skip; otherwise the threshold's contour shows as a dark line (2.4).
    float rippleAmount = clamp(u.organismShape.z, 0.0f, 1.0f) * 0.022f;
    float ridgeAmount = clamp(u.organismShape.w, 0.0f, 1.0f) * 0.035f;
    float kDetailBound = 0.12f + rippleAmount + ridgeAmount;
    if (kSkipFarDetail && d > kDetailBound * 2.0f) { return (d - kDetailBound) * formScale; }
    //    Two-octave fBm. A swizzle + offset decorrelates the second octave
    //    (a rotation, as in auralis_fbm, would break the texture's tiling).
    //    The drift runs on the surface clock, so music can speed the surface
    //    up without touching the large-scale motion (milestone 4.2).
    float surfaceClock = u.surfaceTime + structureSeed * 13.0f;
    float3 octave1 = q * 1.9f + float3(0.0f, -0.07f * surfaceClock, 0.0f) + seedOffset;
    float3 octave2 = octave1.yzx * 2.02f + float3(5.3f, 1.7f, 9.2f);
    float detail = kPrecise
        ? 0.5f * auralis_gradientNoisePeriodic(octave1, kDetailFieldPeriod)
          + 0.25f * auralis_gradientNoisePeriodic(octave2, kDetailFieldPeriod)
        : 0.5f * auralis_sampleDetailField(detailField, octave1)
          + 0.25f * auralis_sampleDetailField(detailField, octave2);
    d += u.deformation * detailAmount * 0.11f * detail;
    // Skin (5.1c, revised after "cheap" live feedback on sine rings and
    // bands): both effects come from the body's own noise, so they read as
    // the same tissue reacting, not a pattern laid on top.
    //  - Shiver (hi-hats): a finer third octave of the same detail noise
    //    rises for a moment, like goosebumps.
    //  - Wrinkles (harmony): ridged noise (1 − |n|, sharpened) creases the
    //    skin along the noise's zero lines, so folds wander organically.
    if (rippleAmount > 0.0f) {
        float3 octave3 = octave2.zxy * 2.07f + float3(2.1f, 7.7f, 3.9f);
        float fine = kPrecise ? auralis_gradientNoisePeriodic(octave3, kDetailFieldPeriod)
                              : auralis_sampleDetailField(detailField, octave3);
        d += rippleAmount * fine;
    }
    if (ridgeAmount > 0.0f) {
        float3 creaseInput = q * 1.1f + seedOffset.zxy + float3(0.0f, -0.03f * surfaceClock, 0.0f);
        float crease = kPrecise ? auralis_gradientNoisePeriodic(creaseInput, kDetailFieldPeriod)
                                : auralis_sampleDetailField(detailField, creaseInput);
        float ridge = 1.0f - saturate(abs(crease) * 2.2f);
        d -= ridgeAmount * ridge * ridge * ridge;
    }
    return d * formScale;
}

/// Fast distance to one structure (texture noise): marching, occlusion, particles.
inline float auralis_structureDistance(float3 p, constant StructureData& s, constant FrameUniforms& u,
                                       texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_structureDistanceImpl<false>(p, s, u, warpField, detailField);
}

/// Distance with continuous detail everywhere (no far-field shortcut), for
/// lookups whose value is shaded directly, such as ambient occlusion.
inline float auralis_structureDistanceSmooth(float3 p, constant StructureData& s, constant FrameUniforms& u,
                                             texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_structureDistanceImpl<false, false>(p, s, u, warpField, detailField);
}

/// SDF gradient via the 4-tap tetrahedron method (4 evaluations, not 6).
/// `h` is the world-space offset; callers widen it with distance so far
/// surfaces are not shaded with sub-pixel (aliasing) detail.
template <bool kPrecise>
inline float3 auralis_structureNormalImpl(float3 p, float h, constant StructureData& s, constant FrameUniforms& u,
                                          texture3d<half> warpField, texture3d<half> detailField) {
    const float2 k = float2(1.0f, -1.0f);
    return normalize(k.xyy * auralis_structureDistanceImpl<kPrecise>(p + k.xyy * h, s, u, warpField, detailField) +
                     k.yyx * auralis_structureDistanceImpl<kPrecise>(p + k.yyx * h, s, u, warpField, detailField) +
                     k.yxy * auralis_structureDistanceImpl<kPrecise>(p + k.yxy * h, s, u, warpField, detailField) +
                     k.xxx * auralis_structureDistanceImpl<kPrecise>(p + k.xxx * h, s, u, warpField, detailField));
}

/// Smooth shading normal (analytic noise).
inline float3 auralis_structureNormal(float3 p, float h, constant StructureData& s, constant FrameUniforms& u,
                                      texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_structureNormalImpl<true>(p, h, s, u, warpField, detailField);
}

/// Cheap approximate normal (texture noise) for the particle simulation.
inline float3 auralis_structureNormalFast(float3 p, constant StructureData& s, constant FrameUniforms& u,
                                          texture3d<half> warpField, texture3d<half> detailField) {
    return auralis_structureNormalImpl<false>(p, 0.0025f, s, u, warpField, detailField);
}

/// World-space bounding radius of a structure (see kOrganismBoundingRadius),
/// widened by the music's vertical stretch (5.1c).
inline float auralis_structureBoundingRadius(constant StructureData& s, constant FrameUniforms& u) {
    float axial = 1.0f + max(clamp(u.organismShape.y, -0.3f, 1.0f), 0.0f) * 0.35f;
    return kOrganismBoundingRadius * axial * s.centerScale.w;
}

#endif
