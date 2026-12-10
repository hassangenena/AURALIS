// Scene pass: raymarches the world's structures into an HDR colour target plus a
// linear-depth target (distance along the view ray). Tone mapping, bloom and
// dithering happen later in Post.metal; particles read the depth target to
// fade where they pass behind the body.

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
#include "Common.h"
#include "Organism.h"
using namespace metal;

/// Depth written for rays that hit nothing.
constant float kFarDepth = 1.0e4f;

struct SceneFragmentOut {
    half4 color [[color(0)]];   // linear HDR radiance (rgba16Float)
    float depth [[color(1)]];   // distance from camera along the ray (r32Float)
};

/// Ray / sphere intersection. Returns (tNear, tFar); tNear > tFar on miss.
static float2 intersectSphere(float3 origin, float3 direction, float3 center, float radius) {
    float3 offset = origin - center;
    float b = dot(offset, direction);
    float c = dot(offset, offset) - radius * radius;
    float h = b * b - c;
    if (h < 0.0f) { return float2(1.0f, -1.0f); }
    h = sqrt(h);
    return float2(-b - h, -b + h);
}

/// Deep, slightly uneven atmospheric backdrop with a faint drifting haze.
/// Values are LINEAR light: the sRGB output lifts them considerably.
static float3 backgroundColor(float3 direction, constant FrameUniforms& u) {
    float vertical = direction.y * 0.5f + 0.5f;
    float3 deep = float3(0.0010f, 0.0014f, 0.0035f);
    float3 upper = float3(0.0035f, 0.0055f, 0.0120f);
    float3 color = mix(deep, upper, smoothstep(0.0f, 1.0f, vertical));
    float haze = auralis_gradientNoise(direction * 2.2f + float3(0.0f, 0.0f, u.time * 0.015f) + u.seed);
    color += float3(0.0020f, 0.0035f, 0.0060f) * (0.5f + 0.5f * haze);
    return color;
}

/// Fraction of a surface's light replaced by atmosphere at distance `travelled`.
/// Gentle near the anchor, strong for the far layers: this is what separates
/// the depth planes (aerial perspective).
static float atmosphereFog(float travelled) {
    return 1.0f - exp(-max(travelled - 3.0f, 0.0f) * 0.065f);
}

static float3 shadeSurface(float3 p, float3 n, float3 viewDirection, float travelled, StructureData structure,
                           constant FrameUniforms& u, texture3d<half> warpField, texture3d<half> detailField) {
    const float3 keyDirection = normalize(float3(0.55f, 0.75f, 0.35f));
    const float3 keyColor = float3(1.00f, 0.92f, 0.85f);
    const float3 fillColor = float3(0.18f, 0.30f, 0.55f);

    float facing = saturate(dot(n, viewDirection));
    float fresnel = pow(1.0f - facing, 3.0f);

    // Wrapped diffuse: light bleeds past the terminator, a cheap stand-in for
    // subsurface scattering that gives a soft, translucent look.
    float wrap = 0.55f;
    float diffuse = saturate((dot(n, keyDirection) + wrap) / (1.0f + wrap));

    // Thin-film-like iridescence: hue depends on view angle and drifts slowly.
    float3 local = (p - structure.centerScale.xyz) / structure.centerScale.w;
    float filmPhase = facing * 0.9f + 0.12f * auralis_gradientNoise(local * 1.3f + u.seed + structure.parameters.y)
                    + u.time * 0.006f;
    float3 iridescent = auralis_palette(filmPhase,
                                        float3(0.50f, 0.50f, 0.55f),
                                        float3(0.45f, 0.40f, 0.45f),
                                        float3(1.00f, 1.00f, 1.00f),
                                        float3(0.00f, 0.15f, 0.30f));

    float3 bodyColor = float3(0.05f, 0.11f, 0.16f);
    float3 color = bodyColor * (0.25f + keyColor * diffuse * 0.9f);
    color += fillColor * 0.10f * saturate(-n.y * 0.5f + 0.5f);
    color += iridescent * fresnel * 0.55f;                       // pearlescent sheen

    float3 halfVector = normalize(keyDirection + viewDirection);
    float specular = pow(saturate(dot(n, halfVector)), 48.0f);
    color += keyColor * specular * 0.45f;                        // soft highlight (feeds bloom)

    // Back-light transmission through thin regions.
    float transmission = pow(saturate(dot(viewDirection, -keyDirection)), 3.0f) * (1.0f - facing);
    color += float3(0.30f, 0.55f, 0.65f) * transmission * 0.35f;

    // One-sample ambient occlusion along the normal darkens creases between lobes.
    float aoReach = 0.18f * structure.centerScale.w;
    float occlusion = saturate(auralis_structureDistance(p + n * aoReach, structure, u, warpField, detailField) / aoReach);
    color *= 0.55f + 0.45f * occlusion;

    // Depth fog keeps the body embedded in the atmosphere.
    return mix(color, backgroundColor(-viewDirection, u), atmosphereFog(travelled));
}

/// Halo light picked up by a ray that passes near (but misses) a structure.
constant float3 kHaloColor = float3(0.020f, 0.045f, 0.080f);

fragment SceneFragmentOut auralis_sceneFragment(FullscreenVertexOut in [[stage_in]],
                                                constant FrameUniforms& u [[buffer(0)]],
                                                constant StructureData* structures [[buffer(1)]],
                                                texture3d<half> warpField [[texture(0)]],
                                                texture3d<half> detailField [[texture(1)]]) {
    float3 rayOrigin = u.cameraPosition;
    float3 rayDirection = normalize(u.cameraForward +
                                    in.ndc.x * u.aspect * u.tanHalfFov * u.cameraRight +
                                    in.ndc.y * u.tanHalfFov * u.cameraUp);

    // Structures arrive sorted near → far by the CPU (FrameRenderer), so
    // the first surface found is almost always the visible one and later
    // structures are skipped by their bounds alone. The nearest-hit test below
    // keeps the result correct in any order; the sort only saves work. (A
    // per-pixel sort was tried: its dynamically indexed arrays spilled out of
    // registers and doubled the cost even with one structure.)
    float3 halo = 0.0f;           // glow from structures the ray passes in front of
    float hitDistance = kFarDepth;
    int hitStructure = -1;

    int count = min(u.structureCount, kAuralisMaxStructures);
    for (int i = 0; i < count; ++i) {
        StructureData s = structures[i];
        float radius = auralis_structureBoundingRadius(s);
        float2 bounds = intersectSphere(rayOrigin, rayDirection, s.centerScale.xyz, radius);
        // Skip structures the ray misses, or that lie behind the surface found so far.
        if (bounds.x >= bounds.y || bounds.y <= 0.0f || bounds.x >= hitDistance) { continue; }

        float scale = s.centerScale.w;
        float travelled = max(bounds.x, 0.0f);
        float end = min(bounds.y, hitDistance);
        bool hit = false;
        // Glow is INTEGRATED along the ray (density × step length), measured
        // in the structure's local units so every structure gets the same halo
        // shape regardless of size (Phase 1 known issue #2: ripple lines).
        float glow = 0.0f;
        float lastDistance = 1e5f;
        for (int step = 0; step < u.maxSteps && travelled < end; ++step) {
            float3 p = rayOrigin + rayDirection * travelled;
            float distance = auralis_structureDistance(p, s, u, warpField, detailField);
            lastDistance = distance;
            if (distance < 0.0012f * travelled) { hit = true; break; }
            float stepLength = distance * 0.72f;  // under-step: SDF is not exactly Lipschitz
            glow += exp(-max(distance / scale, 0.0f) * 4.0f) * min(stepLength / scale, 0.25f);
            travelled += stepLength;
        }
        // Grazing rays creep along the silhouette in many tiny steps and can
        // exhaust the step budget just short of the surface. Treating those
        // near-misses as hits removes the dark "crack" lines they would leave.
        if (!hit && lastDistance < 0.02f * scale && travelled < end) { hit = true; }
        if (hit) {
            hitDistance = travelled;
            hitStructure = i;
        } else {
            // Fade the halo toward the bounding sphere's silhouette so its edge
            // never shows, and into the atmosphere with distance.
            float rayToCenter = length(cross(rayOrigin - s.centerScale.xyz, rayDirection));
            float edgeFade = 1.0f - smoothstep(radius * 0.55f, radius * 0.95f, rayToCenter);
            float centerDistance = max(dot(s.centerScale.xyz - rayOrigin, rayDirection), 0.0f);
            halo += kHaloColor * glow * edgeFade * s.parameters.x * (1.0f - atmosphereFog(centerDistance));
        }
    }

    float3 color;
    if (hitStructure >= 0) {
        StructureData s = structures[hitStructure];
        float3 p = rayOrigin + rayDirection * hitDistance;
        // Widen the normal's finite-difference step with distance (≈ pixel
        // footprint) so far surfaces do not alias.
        float normalStep = max(0.0025f, 0.0006f * hitDistance);
        float3 n = auralis_structureNormal(p, normalStep, s, u, warpField, detailField);
        color = shadeSurface(p, n, -rayDirection, hitDistance, s, u, warpField, detailField);
    } else {
        color = backgroundColor(rayDirection, u);
    }
    color += halo;

    SceneFragmentOut out;
    out.color = half4(half3(color), 1.0h);
    out.depth = hitDistance;
    return out;
}
