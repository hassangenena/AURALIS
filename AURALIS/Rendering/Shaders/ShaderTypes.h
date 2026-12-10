// Shared CPU/GPU data layouts.
//
// This header is included by Metal shaders AND imported into Swift through the
// target's bridging header, so each struct layout is defined exactly once.
// Use simd types only: they have identical size/alignment in C and MSL.
// Layout sizes are pinned by MetalPipelineTests.

#ifndef AURALIS_SHADER_TYPES_H
#define AURALIS_SHADER_TYPES_H

#include <simd/simd.h>

/// Per-frame constants shared by every pass (scene, particles).
typedef struct {
    /// World → clip transform for rasterised content (particles). Matches the
    /// raymarcher's camera exactly so both layers line up.
    simd_float4x4 viewProjection;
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
    /// World-time advanced since the previous frame (0 on the first frame).
    float deltaTime;
    /// Multiplier on particle flow speed (1 = nominal).
    float particleFlow;
    /// Multiplier on particle light contribution (1 = nominal).
    float particleBrightness;
    /// Number of live particles in the buffer.
    int particleCount;
} FrameUniforms;

/// One GPU particle. Two float4s keep the layout trivially portable.
typedef struct {
    /// xyz = world position, w = remaining life in seconds.
    simd_float4 positionLife;
    /// xyz = velocity (world units / s), w = age in seconds.
    simd_float4 velocityAge;
} Particle;

/// Constants for the bloom and final composite passes.
typedef struct {
    /// 1 / size of the texture being sampled, in texels.
    simd_float2 sourceTexelSize;
    /// Linear-light level above which pixels contribute to bloom.
    float bloomThreshold;
    /// How much blurred bloom is added back.
    float bloomStrength;
    /// Linear exposure multiplier before tone mapping.
    float exposure;
    /// 0 = no vignette, 1 = strong darkening toward the corners.
    float vignette;
    float _padding0;
    float _padding1;
} PostUniforms;

#endif
