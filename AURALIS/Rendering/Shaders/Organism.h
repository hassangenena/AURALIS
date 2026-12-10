// The organism's signed distance field, shared by the scene raymarcher and the
// particle simulation (particles flow around the same surface that is drawn).

#ifndef AURALIS_ORGANISM_H
#define AURALIS_ORGANISM_H

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
using namespace metal;

/// Radius of a sphere guaranteed to contain the whole organism. Rays that miss
/// it skip the march entirely, which keeps empty background pixels cheap.
constant float kOrganismBoundingRadius = 3.0f;

/// Signed distance from `p` to the organic body (see TECHNICAL_DECISIONS TD-003).
///
/// The noise displacement makes this only an approximate (non-Lipschitz)
/// distance, so callers that march must under-step by a safety factor.
inline float auralis_organismDistance(float3 p, constant FrameUniforms& u) {
    float t = u.time;
    float3 seedOffset = float3(u.seed, u.seed * 0.73f, u.seed * 1.31f);

    // 1. Domain warp: displace the sampling position by a slowly flowing
    //    vector noise field, so the form flows and twists rather than wobbles.
    float3 warp = auralis_valueNoise3(p * 0.55f + seedOffset + float3(0.050f, -0.040f, 0.035f) * t);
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
    d += u.deformation * 0.11f * auralis_fbm(q * 1.9f + float3(0.0f, -0.07f * t, 0.0f) + seedOffset, 2);
    return d;
}

/// SDF gradient via the 4-tap tetrahedron method (4 evaluations, not 6).
inline float3 auralis_organismNormal(float3 p, constant FrameUniforms& u) {
    const float h = 0.0025f;
    const float2 k = float2(1.0f, -1.0f);
    return normalize(k.xyy * auralis_organismDistance(p + k.xyy * h, u) +
                     k.yyx * auralis_organismDistance(p + k.yyx * h, u) +
                     k.yxy * auralis_organismDistance(p + k.yxy * h, u) +
                     k.xxx * auralis_organismDistance(p + k.xxx * h, u));
}

#endif
