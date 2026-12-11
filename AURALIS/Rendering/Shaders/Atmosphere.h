// Atmosphere helpers shared by the scene raymarch (halos) and the
// atmosphere pass (fog volume and sky). Milestone 2.5, TD-015.

#ifndef AURALIS_ATMOSPHERE_H
#define AURALIS_ATMOSPHERE_H

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
using namespace metal;

/// Depth written for rays that hit nothing.
constant float kFarDepth = 1.0e4f;
/// No fog closer than this to the camera: keeps the anchor crisp.
constant float kFogStart = 3.0f;

/// Deep, slightly uneven atmospheric backdrop with a faint drifting haze, in
/// the current palette. Values are LINEAR light: the sRGB output lifts them.
inline float3 auralis_skyColor(float3 direction, constant FrameUniforms& u) {
    float vertical = direction.y * 0.5f + 0.5f;
    float3 color = mix(u.lighting.skyLow, u.lighting.skyHigh, smoothstep(0.0f, 1.0f, vertical));
    float haze = auralis_gradientNoise(direction * 2.2f + float3(0.0f, 0.0f, u.time * 0.015f) + u.seed);
    color += u.lighting.haze * (0.5f + 0.5f * haze);
    return color;
}

/// Mean-density approximation of how much of a light source at distance
/// `travelled` the atmosphere hides. Used only for halos; surfaces and the sky
/// go through the full volume integral (integrateAtmosphere).
inline float auralis_atmosphereFog(float travelled, constant FrameUniforms& u) {
    return 1.0f - exp(-max(travelled - kFogStart, 0.0f) * u.lighting.atmosphere.x);
}

/// The view ray through a full-screen pixel at normalised device coordinates `ndc`.
inline float3 auralis_viewRay(float2 ndc, constant FrameUniforms& u) {
    return normalize(u.cameraForward + ndc.x * u.aspect * u.tanHalfFov * u.cameraRight +
                     ndc.y * u.tanHalfFov * u.cameraUp);
}

#endif
