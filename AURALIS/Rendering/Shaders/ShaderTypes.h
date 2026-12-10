// Shared CPU/GPU data layouts.
//
// This header is included by Metal shaders AND imported into Swift through the
// target's bridging header, so the struct layout is defined exactly once.
// Use simd types only: they have identical size/alignment in C and MSL.

#ifndef AURALIS_SHADER_TYPES_H
#define AURALIS_SHADER_TYPES_H

#include <simd/simd.h>

/// Per-frame constants for the organic raymarching pass.
typedef struct {
    simd_float3 cameraPosition;
    simd_float3 cameraForward;
    simd_float3 cameraRight;
    simd_float3 cameraUp;
    /// Render target size in pixels.
    simd_float2 resolution;
    /// World time in seconds (pause-aware, never jumps).
    float time;
    /// tan(verticalFOV / 2).
    float tanHalfFov;
    /// Render target width / height.
    float aspect;
    /// 0 = smooth body, 1 = nominal surface detail.
    float deformation;
    /// Per-session offset into the noise field.
    float seed;
    /// Maximum raymarch iterations (quality knob).
    int maxSteps;
} FrameUniforms;

#endif
