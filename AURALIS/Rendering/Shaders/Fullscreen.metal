#include <metal_stdlib>
#include "Common.h"
using namespace metal;

/// Single oversized triangle covering the viewport (3 vertices, no buffer).
/// Shared by the scene, bloom and composite passes.
vertex FullscreenVertexOut auralis_fullscreenVertex(uint vertexID [[vertex_id]]) {
    float2 corner = float2((vertexID << 1) & 2, vertexID & 2);   // (0,0) (2,0) (0,2)
    FullscreenVertexOut out;
    out.ndc = corner * 2.0f - 1.0f;
    out.position = float4(out.ndc, 0.0f, 1.0f);
    out.uv = float2(out.ndc.x * 0.5f + 0.5f, 0.5f - out.ndc.y * 0.5f);
    return out;
}
