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

/// Deep, slightly uneven atmospheric backdrop with a faint drifting haze, in
/// the current palette. Values are LINEAR light: the sRGB output lifts them.
static float3 backgroundColor(float3 direction, constant FrameUniforms& u) {
    float vertical = direction.y * 0.5f + 0.5f;
    float3 color = mix(u.lighting.skyLow, u.lighting.skyHigh, smoothstep(0.0f, 1.0f, vertical));
    float haze = auralis_gradientNoise(direction * 2.2f + float3(0.0f, 0.0f, u.time * 0.015f) + u.seed);
    color += u.lighting.haze * (0.5f + 0.5f * haze);
    return color;
}

/// Fraction of a surface's light replaced by atmosphere at distance `travelled`.
/// Gentle near the anchor, strong for the far layers: this is what separates
/// the depth planes (aerial perspective).
static float atmosphereFog(float travelled) {
    return 1.0f - exp(-max(travelled - 3.0f, 0.0f) * 0.065f);
}

/// Lights one surface point with the scene's rig and the structure's material
/// (TD-014). One branch-free model covers every material family: the CPU
/// sets the terms a family does not use to zero.
static float3 shadeSurface(float3 p, float3 n, float3 viewDirection, float travelled, constant StructureData& structure,
                           constant FrameUniforms& u, texture3d<half> warpField, texture3d<half> detailField) {
    constant SceneLighting& light = u.lighting;
    constant SurfaceMaterial& m = structure.material;
    float3 keyDirection = light.keyDirection;

    float facing = saturate(dot(n, viewDirection));
    float fresnel = pow(1.0f - facing, 3.0f);

    // Wrapped diffuse: light bleeds past the terminator, a cheap stand-in for
    // subsurface scattering. More wrap reads softer and more translucent.
    float wrap = m.albedoWrap.w;
    float diffuse = saturate((dot(n, keyDirection) + wrap) / (1.0f + wrap));

    // Thin-film-like iridescence: hue depends on view angle and drifts slowly.
    float3 local = (p - structure.centerScale.xyz) / structure.centerScale.w;
    float pattern = auralis_gradientNoise(local * 1.3f + u.seed + structure.parameters.y);
    float filmPhase = facing * 0.9f + 0.12f * pattern + u.time * 0.006f;
    float3 iridescent = auralis_palette(filmPhase,
                                        float3(0.50f, 0.50f, 0.55f),
                                        float3(0.45f, 0.40f, 0.45f),
                                        float3(1.00f, 1.00f, 1.00f),
                                        m.film.xyz);

    float3 color = m.albedoWrap.rgb * (0.25f + light.keyColor * diffuse * 0.9f);
    color += light.fillColor * 0.10f * saturate(-n.y * 0.5f + 0.5f);
    color += iridescent * fresnel * m.film.w;                   // pearlescent sheen

    float3 halfVector = normalize(keyDirection + viewDirection);
    float specular = pow(saturate(dot(n, halfVector)), m.response.x);
    color += light.keyColor * specular * m.response.y;         // highlight (feeds bloom)

    // Velvet: soft sheen at grazing angles, tinted by the body and the lights.
    float sheen = pow(1.0f - facing, 1.6f) * (0.35f + 0.65f * diffuse);
    color += (m.albedoWrap.rgb * 2.5f + light.fillColor * 0.15f) * sheen * m.response.z;

    // Back-light transmission through thin regions.
    float transmission = pow(saturate(dot(viewDirection, -keyDirection)), 3.0f) * (1.0f - facing);
    color += m.transmission.rgb * transmission * m.transmission.w;
    // Clear materials: light passing through the thin silhouette from any side.
    color += m.transmission.rgb * pow(1.0f - facing, 2.0f) * (0.4f + 0.6f * diffuse) * m.optics.x;

    // One-sample ambient occlusion along the normal darkens creases between
    // lobes. Uses the smooth distance: the march's far-field shortcut would
    // draw its threshold as a dark contour line here.
    float aoReach = 0.18f * structure.centerScale.w;
    float occlusion = saturate(auralis_structureDistanceSmooth(p + n * aoReach, structure, u, warpField, detailField)
                               / aoReach);
    color *= 0.55f + 0.45f * occlusion;

    // Luminous: bioluminescent veins along the zero-crossings of a slowly
    // drifting noise, with a soft halo around them, pulsing gently and
    // strongest in creases. Emission is not darkened by occlusion.
    if (any(m.emission.rgb > 0.0f)) {
        float t = structure.parameters.w;
        float field = auralis_gradientNoise(local * m.response.w * 1.6f + float3(0.0f, -0.04f * t, 0.03f * t)
                                            + structure.parameters.y * 1.37f);
        float vein = 1.0f - smoothstep(0.0f, 0.07f, abs(field));
        float aura = 1.0f - smoothstep(0.0f, 0.30f, abs(field));
        float pulse = 0.6f + 0.4f * sin(t * m.emission.w + pattern * 4.0f);
        float glow = (vein * 0.75f + aura * 0.25f) * pulse * (0.6f + 0.4f * (1.0f - occlusion));
        color += m.emission.rgb * glow * (0.4f + 0.6f * facing);
    }

    // Depth fog keeps the body embedded in the atmosphere.
    return mix(color, backgroundColor(-viewDirection, u), atmosphereFog(travelled));
}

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
        constant StructureData& s = structures[i];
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
            // Under-step (the SDF is not exactly Lipschitz), but never by less
            // than ~a pixel's footprint: rays grazing a lobe's silhouette
            // would otherwise spend the whole budget creeping along it and
            // show the background through the crease behind it (the dark
            // line noted in 2.2–2.3; fixed in 2.4).
            float stepLength = max(distance * 0.72f, 0.003f * travelled);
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
            halo += u.lighting.halo * glow * edgeFade * s.parameters.x * (1.0f - atmosphereFog(centerDistance));
        }
    }

    float3 color;
    if (hitStructure >= 0) {
        constant StructureData& s = structures[hitStructure];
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
