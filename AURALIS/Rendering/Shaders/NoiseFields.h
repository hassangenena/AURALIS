// Precomputed (baked) noise fields, sampled with hardware trilinear filtering.
//
// Why (TECHNICAL_DECISIONS TD-012): the organism SDF is evaluated tens of
// times per pixel. Computing its noise analytically cost 24 integer hashes
// plus interpolation per evaluation; a filtered 3D texture lookup replaces 8
// hashes with one sample. The fields tile seamlessly (periodic hashes), with
// periods larger than the visible structure so repetition is not noticeable.

#ifndef AURALIS_NOISE_FIELDS_H
#define AURALIS_NOISE_FIELDS_H

#include <metal_stdlib>
using namespace metal;

/// Warp field: vector value noise, period 8 cells, 8 texels per cell (64³).
constant float kWarpFieldPeriod = 8.0f;
/// Detail field: scalar gradient noise, period 16 cells, 8 texels per cell (128³).
constant float kDetailFieldPeriod = 16.0f;

constexpr sampler kNoiseFieldSampler(filter::linear, address::repeat, coord::normalized);

/// Vector noise in [-1, 1]^3 at `p` (noise-cell units), from the warp texture.
inline float3 auralis_sampleWarpField(texture3d<half> field, float3 p) {
    return float3(field.sample(kNoiseFieldSampler, p / kWarpFieldPeriod).rgb);
}

/// Scalar gradient noise (≈[-1, 1]) at `p` (noise-cell units), from the detail texture.
inline float auralis_sampleDetailField(texture3d<half> field, float3 p) {
    return float(field.sample(kNoiseFieldSampler, p / kDetailFieldPeriod).r);
}

#endif
