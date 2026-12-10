// Post-processing: bloom prefilter and final composite (exposure, bloom,
// vignette, tone mapping, dithering). Everything before this is linear HDR.

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Common.h"
using namespace metal;

constexpr sampler kLinearClamp(filter::linear, address::clamp_to_edge);

/// Downsamples the HDR scene to quarter resolution and keeps only the bright
/// part (soft threshold). Four bilinear taps one source texel off-centre cover
/// a 4×4 texel footprint, which avoids sparkle when highlights move.
fragment half4 auralis_bloomPrefilter(FullscreenVertexOut in [[stage_in]],
                                      texture2d<half> hdr [[texture(0)]],
                                      constant PostUniforms& p [[buffer(0)]]) {
    float2 o = p.sourceTexelSize;
    float3 c = 0.25f * (float3(hdr.sample(kLinearClamp, in.uv + float2(-o.x, -o.y)).rgb) +
                        float3(hdr.sample(kLinearClamp, in.uv + float2( o.x, -o.y)).rgb) +
                        float3(hdr.sample(kLinearClamp, in.uv + float2(-o.x,  o.y)).rgb) +
                        float3(hdr.sample(kLinearClamp, in.uv + float2( o.x,  o.y)).rgb));
    float brightness = max(c.r, max(c.g, c.b));
    float contribution = max(brightness - p.bloomThreshold, 0.0f) / max(brightness, 1e-4f);
    return half4(half3(c * contribution), 1.0h);
}

fragment float4 auralis_composite(FullscreenVertexOut in [[stage_in]],
                                  texture2d<half> hdr [[texture(0)]],
                                  texture2d<half> bloom [[texture(1)]],
                                  constant PostUniforms& p [[buffer(0)]]) {
    float3 color = float3(hdr.sample(kLinearClamp, in.uv).rgb);
    color += float3(bloom.sample(kLinearClamp, in.uv).rgb) * p.bloomStrength;
    color *= p.exposure;

    // Gentle vignette pulls focus inward and darkens corners where desktop
    // icons and the menu bar sit.
    float edge = smoothstep(0.45f, 1.45f, length(in.ndc));
    color *= 1.0f - p.vignette * edge;

    color = auralis_toneMapACES(color * 1.15f);
    color += auralis_dither(in.position.xy) / 255.0f;
    // Output is linear; the sRGB drawable applies the transfer function.
    return float4(color, 1.0f);
}
