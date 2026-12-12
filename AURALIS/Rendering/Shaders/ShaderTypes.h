// Shared CPU/GPU data layouts.
//
// This header is included by Metal shaders AND imported into Swift through the
// target's bridging header, so each struct layout is defined exactly once.
// Use simd types only: they have identical size/alignment in C and MSL.
// Layout sizes are pinned by MetalPipelineTests.

#ifndef AURALIS_SHADER_TYPES_H
#define AURALIS_SHADER_TYPES_H

#include <simd/simd.h>

/// Number of structures that cast shadows into the fog.
#define kAuralisShadowCasters 3

/// The lighting rig and colour palette of one frame (milestone 2.4, TD-014).
/// Resolved on the CPU from LightingCycle, which crossfades slowly between
/// palette moods. All colours are LINEAR light.
typedef struct {
    /// Unit vector toward the key light; it orbits slowly.
    simd_float3 keyDirection;
    simd_float3 keyColor;
    /// Cool light from below / the sky dome.
    simd_float3 fillColor;
    /// Light transmitted through thin regions when the key is behind the body.
    simd_float3 rimColor;
    /// Background gradient: bottom and top of the sky dome.
    simd_float3 skyLow;
    simd_float3 skyHigh;
    /// Faint drifting haze added to the background.
    simd_float3 haze;
    /// Glow around structures for rays that pass near them.
    simd_float3 halo;
    /// Particle tints: the two ends of the per-particle colour range.
    simd_float3 particleDeep;
    simd_float3 particlePale;
    /// Atmosphere (milestone 2.5, TD-015): x = mean fog density (1/units),
    /// y = key-light in-scattering strength, z = phase anisotropy g (0 = even,
    /// toward 1 = strongly forward), w = time used to drift the fog volume.
    simd_float4 atmosphere;
    /// Structures whose shadows the fog shows as light shafts, nearest first:
    /// xyz = centre, w = shadow radius (0 = unused). Chosen on the CPU so the
    /// fog loop tests a fixed, small set (TD-015).
    simd_float4 shadowCasters[kAuralisShadowCasters];
} SceneLighting;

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
    /// Number of valid entries in the structure array (≤ kAuralisMaxStructures).
    int structureCount;
    /// Clock of the fine surface drift (seconds). Equals world time unless
    /// music speeds the surface up (milestone 4.2); integrated, never jumps.
    float surfaceTime;
    /// Strength of the large-scale domain warp (0.55 = nominal).
    float warpAmount;
    /// Lighting rig and palette for this frame.
    SceneLighting lighting;
    /// Music-driven organism changes (5.1c, OrganismState): x = twist,
    /// y = stretch, z = ripple, w = ridges (amounts, about 0…1).
    simd_float4 organismShape;
    /// rgb = inner-light colour × strength (linear, 0 = off), w = unused.
    simd_float4 organismLight;
} FrameUniforms;

/// Upper bound on simultaneously drawn structures (WorldGenerator slots).
#define kAuralisMaxStructures 8

/// How a structure's surface responds to light (milestone 2.4, TD-014).
/// Built on the CPU from a material family and the current palette, so a
/// shader evaluates every family with the same branch-free code.
typedef struct {
    /// rgb = body colour, w = diffuse wrap 0…1 (higher = softer, more translucent).
    simd_float4 albedoWrap;
    /// rgb = colour of light transmitted through thin regions, w = strength.
    simd_float4 transmission;
    /// rgb = thin-film palette phase, w = iridescent sheen strength.
    simd_float4 film;
    /// rgb = emitted HDR colour (0 = no emission), w = pulse rate (rad/s).
    simd_float4 emission;
    /// x = specular exponent, y = specular strength, z = velvet sheen strength,
    /// w = spatial frequency of the emission pattern.
    simd_float4 response;
    /// x = thin-edge glow (light passing through the silhouette, for clear
    /// materials), yzw reserved (0).
    simd_float4 optics;
} SurfaceMaterial;

/// One organic structure in the world, laid out on the CPU by WorldGenerator.
/// The organism SDF is evaluated in the structure's local frame:
/// local = (world - center) / scale.
typedef struct {
    /// xyz = world-space centre, w = uniform scale (1 = the anchor organism).
    simd_float4 centerScale;
    /// x = presence 0…1 (emergence / dissolution),
    /// y = per-structure seed offset (0 for the anchor),
    /// z = surface-detail amount,
    /// w = the structure's own clock in seconds (world time + phase).
    simd_float4 parameters;
    /// The four lobes in local units: xyz = centre, w = radius. Computed on the
    /// CPU once per frame (TD-013): they depend only on time, and evaluating
    /// their 16 sines per raymarch step doubled the scene cost.
    simd_float4 lobes[4];
    /// Surface material for this frame.
    SurfaceMaterial material;
} StructureData;

/// One GPU particle. Two float4s keep the layout trivially portable.
typedef struct {
    /// xyz = world position, w = remaining life in seconds.
    simd_float4 positionLife;
    /// xyz = velocity (world units / s), w = age in seconds.
    simd_float4 velocityAge;
} Particle;

/// Upper bound on calm zones (CompositionLayout.maxZones).
#define kAuralisMaxCalmZones 4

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
    /// How strongly calm zones are quieted (0 = off, 1 = nominal). Milestone 2.6.
    float calmStrength;
    /// Soft edge around each calm zone, as a fraction of the screen WIDTH.
    float calmFeather;
    /// Calm zones in UV space (x0, y0, x1, y1; origin top-left, y down).
    /// Unused entries are zero (empty).
    simd_float4 calmZones[kAuralisMaxCalmZones];
    /// Screen width / height (to make the feather round, not stretched).
    float aspect;
    float _padding0;
    float _padding1;
    float _padding2;
} PostUniforms;

#endif
