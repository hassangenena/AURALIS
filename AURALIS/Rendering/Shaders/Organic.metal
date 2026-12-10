// Phase 1 organic body: a raymarched signed distance field.
//
// Technique choice (see TECHNICAL_DECISIONS.md, TD-003): a full-screen
// fragment shader sphere-traces an SDF made of smoothly merged lobes
// (metaball-like), domain-warped by slowly flowing gradient noise and finished
// with fBm surface detail. SDFs give continuous deformation, merging and
// splitting "for free", with no mesh rebuilds and no CPU work per frame.

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
using namespace metal;

struct FullscreenVertexOut {
    float4 position [[position]];
    /// Normalised device coordinates in [-1, 1], y up.
    float2 ndc;
};

/// Single oversized triangle that covers the viewport (3 vertices, no buffer).
vertex FullscreenVertexOut auralis_fullscreenVertex(uint vertexID [[vertex_id]]) {
    float2 uv = float2((vertexID << 1) & 2, vertexID & 2);
    FullscreenVertexOut out;
    out.ndc = uv * 2.0f - 1.0f;
    out.position = float4(out.ndc, 0.0f, 1.0f);
    return out;
}

// MARK: - Scene definition

/// Radius of a sphere guaranteed to contain the whole organism. Rays that miss
/// it skip the march entirely, which keeps empty background pixels cheap.
constant float kBoundingRadius = 3.0f;

/// Signed distance from `p` to the organic body.
///
/// Note: the noise displacement makes this only an approximate (non-Lipschitz)
/// distance, so the marcher under-steps by a safety factor.
static float organismDistance(float3 p, constant FrameUniforms& u) {
    float t = u.time;
    float3 seedOffset = float3(u.seed, u.seed * 0.73f, u.seed * 1.31f);

    // 1. Domain warp: displace the sampling position by a slowly flowing
    //    vector noise field. This is what makes the form "flow" and twist
    //    rather than simply wobble. One vector-noise lookup (8 hashes).
    float3 warp = auralis_valueNoise3(p * 0.55f + seedOffset + float3(0.050f, -0.040f, 0.035f) * t);
    float3 q = p + 0.55f * warp;

    // 2. Body: a core plus four lobes on slow, mutually incommensurate orbits.
    //    Smooth-union merging lets lobes bud off and re-absorb continuously.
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

    // 3. Fine organic surface detail, drifting upward like a slow current.
    //    The detail term is bounded by |amplitude| < kDetailBound, so while the
    //    ray is farther than that from the coarse surface it cannot change the
    //    step meaningfully: skip it. This removes most fBm evaluations.
    const float kDetailBound = 0.12f;
    if (d > kDetailBound * 2.0f) { return d - kDetailBound; }
    d += u.deformation * 0.11f * auralis_fbm(q * 1.9f + float3(0.0f, -0.07f * t, 0.0f) + seedOffset, 2);
    return d;
}

/// Surface normal from the SDF gradient using the 4-tap tetrahedron method
/// (4 evaluations instead of 6 for central differences).
static float3 organismNormal(float3 p, constant FrameUniforms& u) {
    const float h = 0.0025f;
    const float2 k = float2(1.0f, -1.0f);
    return normalize(k.xyy * organismDistance(p + k.xyy * h, u) +
                     k.yyx * organismDistance(p + k.yyx * h, u) +
                     k.yxy * organismDistance(p + k.yxy * h, u) +
                     k.xxx * organismDistance(p + k.xxx * h, u));
}

/// Ray / origin-centred sphere intersection. Returns (tNear, tFar) or tNear > tFar on miss.
static float2 intersectBoundingSphere(float3 origin, float3 direction, float radius) {
    float b = dot(origin, direction);
    float c = dot(origin, origin) - radius * radius;
    float h = b * b - c;
    if (h < 0.0f) { return float2(1.0f, -1.0f); }
    h = sqrt(h);
    return float2(-b - h, -b + h);
}

// MARK: - Shading

/// Deep, slightly uneven atmospheric backdrop with a faint drifting haze.
static float3 backgroundColor(float3 direction, constant FrameUniforms& u) {
    float vertical = direction.y * 0.5f + 0.5f;
    // Values are LINEAR light: the sRGB target lifts them considerably, so
    // "deep navy" on screen needs very small numbers here.
    float3 deep = float3(0.0010f, 0.0014f, 0.0035f);
    float3 upper = float3(0.0035f, 0.0055f, 0.0120f);
    float3 color = mix(deep, upper, smoothstep(0.0f, 1.0f, vertical));
    float haze = auralis_gradientNoise(direction * 2.2f + float3(0.0f, 0.0f, u.time * 0.015f) + u.seed);
    color += float3(0.0020f, 0.0035f, 0.0060f) * (0.5f + 0.5f * haze);
    return color;
}

static float3 shadeSurface(float3 p, float3 n, float3 viewDirection, float travelled, constant FrameUniforms& u) {
    const float3 keyDirection = normalize(float3(0.55f, 0.75f, 0.35f));
    const float3 keyColor = float3(1.00f, 0.92f, 0.85f);
    const float3 fillColor = float3(0.18f, 0.30f, 0.55f);

    float facing = saturate(dot(n, viewDirection));
    float fresnel = pow(1.0f - facing, 3.0f);

    // Wrapped diffuse: light bleeds past the terminator, a cheap stand-in for
    // subsurface scattering that gives a soft, fleshy/translucent look.
    float wrap = 0.55f;
    float diffuse = saturate((dot(n, keyDirection) + wrap) / (1.0f + wrap));

    // Thin-film-like iridescence: hue depends on view angle and drifts slowly.
    float filmPhase = facing * 0.9f + 0.12f * auralis_gradientNoise(p * 1.3f + u.seed) + u.time * 0.006f;
    float3 iridescent = auralis_palette(filmPhase,
                                        float3(0.50f, 0.50f, 0.55f),
                                        float3(0.45f, 0.40f, 0.45f),
                                        float3(1.00f, 1.00f, 1.00f),
                                        float3(0.00f, 0.15f, 0.30f));

    float3 bodyColor = float3(0.05f, 0.11f, 0.16f);
    float3 color = bodyColor * (0.25f + keyColor * diffuse * 0.9f);
    color += fillColor * 0.10f * saturate(-n.y * 0.5f + 0.5f);

    // Pearlescent sheen at grazing angles.
    color += iridescent * fresnel * 0.55f;

    // Soft, broad specular highlight (no hard hotspots).
    float3 halfVector = normalize(keyDirection + viewDirection);
    float specular = pow(saturate(dot(n, halfVector)), 48.0f);
    color += keyColor * specular * 0.35f;

    // Back-light transmission: light passing through thin regions.
    float transmission = pow(saturate(dot(viewDirection, -keyDirection)), 3.0f) * (1.0f - facing);
    color += float3(0.30f, 0.55f, 0.65f) * transmission * 0.35f;

    // One-sample ambient occlusion along the normal darkens creases between lobes.
    float occlusion = saturate(organismDistance(p + n * 0.18f, u) / 0.18f);
    color *= 0.55f + 0.45f * occlusion;

    // Depth fog keeps the body embedded in the atmosphere.
    float fog = 1.0f - exp(-max(travelled - 3.0f, 0.0f) * 0.12f);
    return mix(color, backgroundColor(-viewDirection, u), fog);
}

/// ACES filmic tone mapping approximation (Narkowicz 2015).
static float3 toneMap(float3 x) {
    return saturate((x * (2.51f * x + 0.03f)) / (x * (2.43f * x + 0.59f) + 0.14f));
}

// MARK: - Fragment entry point

fragment float4 auralis_organicFragment(FullscreenVertexOut in [[stage_in]],
                                        constant FrameUniforms& u [[buffer(0)]]) {
    float3 rayOrigin = u.cameraPosition;
    float3 rayDirection = normalize(u.cameraForward +
                                    in.ndc.x * u.aspect * u.tanHalfFov * u.cameraRight +
                                    in.ndc.y * u.tanHalfFov * u.cameraUp);

    float3 color = backgroundColor(rayDirection, u);
    float closestApproach = 1e5f;

    float2 bounds = intersectBoundingSphere(rayOrigin, rayDirection, kBoundingRadius);
    if (bounds.x < bounds.y && bounds.y > 0.0f) {
        float travelled = max(bounds.x, 0.0f);
        bool hit = false;
        for (int step = 0; step < u.maxSteps && travelled < bounds.y; ++step) {
            float3 p = rayOrigin + rayDirection * travelled;
            float distance = organismDistance(p, u);
            closestApproach = min(closestApproach, distance);
            // Pixel-footprint-relative threshold: farther hits need less precision.
            if (distance < 0.0012f * travelled) { hit = true; break; }
            travelled += distance * 0.72f;  // under-step: SDF is not exactly Lipschitz
        }
        if (hit) {
            float3 p = rayOrigin + rayDirection * travelled;
            float3 n = organismNormal(p, u);
            color = shadeSurface(p, n, -rayDirection, travelled, u);
        } else {
            // Soft glow halo from how close the ray grazed the body. Faded out
            // toward the bounding sphere's silhouette so its edge never shows:
            // rays outside the sphere get no glow, so the glow must reach zero
            // before them.
            float rayToCenter = length(cross(rayOrigin, rayDirection));  // distance from origin to the ray line
            float edgeFade = 1.0f - smoothstep(kBoundingRadius * 0.55f, kBoundingRadius * 0.95f, rayToCenter);
            color += float3(0.035f, 0.075f, 0.13f) * exp(-closestApproach * 5.0f) * edgeFade;
        }
    }

    color = toneMap(color * 1.15f);

    // Tiny ordered noise hides 8-bit banding in the dark gradients.
    float dither = fract(sin(dot(in.position.xy, float2(12.9898f, 78.233f))) * 43758.5453f) - 0.5f;
    color += dither / 255.0f;

    // Output is linear; the sRGB render target applies the transfer function.
    return float4(color, 1.0f);
}
