// One-time kernels that fill the noise-field textures (run at startup).
// Texel centres map to noise coordinates exactly as the samplers in
// NoiseFields.h read them: texel i ↔ ((i + 0.5) / resolution) × period.

#include <metal_stdlib>
#include "Noise.h"
#include "NoiseFields.h"
using namespace metal;

static float3 auralis_texelToNoiseCoordinate(uint3 texel, uint3 size, float period) {
    return (float3(texel) + 0.5f) / float3(size) * period;
}

kernel void auralis_bakeWarpField(texture3d<half, access::write> field [[texture(0)]],
                                  uint3 texel [[thread_position_in_grid]]) {
    uint3 size = uint3(field.get_width(), field.get_height(), field.get_depth());
    if (any(texel >= size)) { return; }
    float3 p = auralis_texelToNoiseCoordinate(texel, size, kWarpFieldPeriod);
    field.write(half4(half3(auralis_valueNoise3Periodic(p, kWarpFieldPeriod)), 0.0h), texel);
}

kernel void auralis_bakeDetailField(texture3d<half, access::write> field [[texture(0)]],
                                    uint3 texel [[thread_position_in_grid]]) {
    uint3 size = uint3(field.get_width(), field.get_height(), field.get_depth());
    if (any(texel >= size)) { return; }
    float3 p = auralis_texelToNoiseCoordinate(texel, size, kDetailFieldPeriod);
    field.write(half4(half(auralis_gradientNoisePeriodic(p, kDetailFieldPeriod))), texel);
}
