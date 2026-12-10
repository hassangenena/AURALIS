// Helpers shared by full-screen passes.

#ifndef AURALIS_COMMON_H
#define AURALIS_COMMON_H

#include <metal_stdlib>
using namespace metal;

struct FullscreenVertexOut {
    float4 position [[position]];
    /// Normalised device coordinates in [-1, 1], y up.
    float2 ndc;
    /// Texture coordinates in [0, 1], y down (Metal texture convention).
    float2 uv;
};

/// ACES filmic tone mapping approximation (Narkowicz 2015).
inline float3 auralis_toneMapACES(float3 x) {
    return saturate((x * (2.51f * x + 0.03f)) / (x * (2.43f * x + 0.59f) + 0.14f));
}

/// Per-pixel noise in [-0.5, 0.5] used to dither away 8-bit banding.
inline float auralis_dither(float2 pixel) {
    return fract(sin(dot(pixel, float2(12.9898f, 78.233f))) * 43758.5453f) - 0.5f;
}

#endif
