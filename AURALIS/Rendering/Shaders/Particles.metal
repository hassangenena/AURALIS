// GPU particle system: initialise, update (compute) and draw (point sprites).
//
// Particles are pure atmosphere: tiny, dim, depth-faded motes that drift in a
// curl-noise flow and part around the organism. They are drawn additively into
// the HDR scene target before bloom, so brighter ones glow softly.

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Noise.h"
#include "Organism.h"
using namespace metal;

// MARK: - Spawning

constant float kSpawnInnerRadius = 1.4f;
constant float kSpawnOuterRadius = 4.6f;
constant float kMaxRadius = 6.0f;

/// Deterministic pseudo-random particle from (index, salt). Positions fill a
/// spherical shell around the organism, denser toward the inside.
static Particle auralis_spawnParticle(uint index, float salt, bool randomizeAge) {
    float3 a = auralis_hash33(float3(float(index), salt, 17.0f));
    float3 b = auralis_hash33(float3(salt, float(index), 91.0f));

    float3 direction = normalize(a + float3(1e-4f, 0.0f, 0.0f));
    float shell = pow(b.x * 0.5f + 0.5f, 0.7f);             // bias toward inner radius
    float radius = mix(kSpawnInnerRadius, kSpawnOuterRadius, shell);
    float lifetime = mix(10.0f, 24.0f, b.y * 0.5f + 0.5f);

    Particle particle;
    particle.positionLife = float4(direction * radius, lifetime);
    // Start at rest; the flow field accelerates particles smoothly.
    float age = randomizeAge ? (b.z * 0.5f + 0.5f) * 6.0f : 0.0f;
    particle.velocityAge = float4(0.0f, 0.0f, 0.0f, age);
    return particle;
}

kernel void auralis_particleInitialize(device Particle* particles [[buffer(0)]],
                                       constant FrameUniforms& u [[buffer(1)]],
                                       uint index [[thread_position_in_grid]]) {
    if (index >= uint(u.particleCount)) { return; }
    // Random starting ages so the first seconds do not fade in all at once.
    particles[index] = auralis_spawnParticle(index, 3.0f + floor(u.seed * 10.0f), true);
}

// MARK: - Flow field

/// Divergence-free velocity field: the curl of a smooth vector potential.
/// Divergence-free flow swirls without sources or sinks, so particles never
/// clump into points or leave empty holes, which reads as fluid motion.
/// Central differences of vector value noise (6 lookups, 48 hashes).
static float3 auralis_curlNoise(float3 p) {
    const float e = 0.12f;
    float3 dx = auralis_valueNoise3(p + float3(e, 0, 0)) - auralis_valueNoise3(p - float3(e, 0, 0));
    float3 dy = auralis_valueNoise3(p + float3(0, e, 0)) - auralis_valueNoise3(p - float3(0, e, 0));
    float3 dz = auralis_valueNoise3(p + float3(0, 0, e)) - auralis_valueNoise3(p - float3(0, 0, e));
    // curl(P) = (∂Pz/∂y − ∂Py/∂z, ∂Px/∂z − ∂Pz/∂x, ∂Py/∂x − ∂Px/∂y)
    return float3(dy.z - dz.y, dz.x - dx.z, dx.y - dy.x) / (2.0f * e);
}

// MARK: - Update

kernel void auralis_particleUpdate(device Particle* particles [[buffer(0)]],
                                   constant FrameUniforms& u [[buffer(1)]],
                                   constant StructureData* structures [[buffer(2)]],
                                   texture3d<half> warpField [[texture(0)]],
                                   texture3d<half> detailField [[texture(1)]],
                                   uint index [[thread_position_in_grid]]) {
    if (index >= uint(u.particleCount)) { return; }
    float dt = u.deltaTime;
    if (dt <= 0.0f) { return; }

    Particle particle = particles[index];
    float3 position = particle.positionLife.xyz;
    float life = particle.positionLife.w - dt;
    float3 velocity = particle.velocityAge.xyz;
    float age = particle.velocityAge.w + dt;

    // 1. Ambient flow: slowly evolving curl field.
    float3 flowInput = position * 0.32f + float3(0.0f, -0.015f, 0.010f) * u.time + u.seed;
    float3 desired = auralis_curlNoise(flowInput) * 0.22f * u.particleFlow;

    // 2. Structure interaction: push out of a soft boundary layer and swirl
    //    tangentially along the surface, so particles part around each body.
    //    Only structures whose bounds reach the particle are evaluated.
    const float kInfluence = 0.7f;
    float distance = 1e5f;
    int count = min(u.structureCount, kAuralisMaxStructures);
    for (int i = 0; i < count; ++i) {
        constant StructureData& s = structures[i];
        float reach = auralis_structureBoundingRadius(s, u) + kInfluence;
        if (length_squared(position - s.centerScale.xyz) > reach * reach) { continue; }
        float structureDistance = auralis_structureDistance(position, s, u, warpField, detailField);
        distance = min(distance, structureDistance);
        if (structureDistance < kInfluence) {
            float3 normal = auralis_structureNormalFast(position, s, u, warpField, detailField);
            float strength = (kInfluence - structureDistance) / kInfluence;
            desired += normal * strength * 0.6f;
            float3 tangent = normalize(cross(normal, float3(0.3f, 1.0f, 0.2f)) + 1e-4f);
            desired += tangent * strength * 0.25f * u.particleFlow;
        }
    }

    // 3. Gentle containment: drift back inward past the spawn shell.
    float radius = length(position);
    desired -= (position / max(radius, 1e-3f)) * 0.08f * smoothstep(kSpawnOuterRadius - 0.5f, kMaxRadius, radius);

    // Inertia: velocity relaxes toward the desired field (time constant ~0.7 s),
    // so changes in the field never produce visible snapping.
    velocity = mix(velocity, desired, 1.0f - exp(-dt * 1.4f));
    position += velocity * dt;

    // Check bounds AFTER integrating: testing the pre-move radius let fast
    // particles overshoot the limit by one step and be stored outside it.
    if (life <= 0.0f || length(position) > kMaxRadius || distance < -0.05f) {
        // Respawn with a salt that changes over time so the field stays fresh.
        particles[index] = auralis_spawnParticle(index, floor(u.time * 7.0f) + 1000.0f, false);
        return;
    }
    particle.positionLife = float4(position, life);
    particle.velocityAge = float4(velocity, age);
    particles[index] = particle;
}

// MARK: - Drawing

struct ParticleVertexOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    /// Distance from the camera, compared against scene depth for soft occlusion.
    float viewDistance;
    float3 color;
};

vertex ParticleVertexOut auralis_particleVertex(const device Particle* particles [[buffer(0)]],
                                                constant FrameUniforms& u [[buffer(1)]],
                                                uint index [[vertex_id]]) {
    Particle particle = particles[index];
    float3 world = particle.positionLife.xyz;
    float life = particle.positionLife.w;
    float age = particle.velocityAge.w;

    ParticleVertexOut out;
    out.position = u.viewProjection * float4(world, 1.0f);
    out.viewDistance = length(world - u.cameraPosition);

    // Projected size of a ~1.5 cm world-space mote. Near particles get larger
    // but proportionally dimmer (below), reading as soft out-of-focus motes
    // rather than sharp dots: that is what creates depth instead of a starfield.
    float pixelsPerUnit = u.resolution.y * 0.5f / (max(out.viewDistance, 0.05f) * u.tanHalfFov);
    float projectedSize = 0.015f * pixelsPerUnit;
    out.pointSize = clamp(projectedSize, 1.0f, 9.0f);
    // Keep total light per particle roughly constant as it grows (energy ∝ 1/area).
    float sizeEnergy = 1.0f / max(out.pointSize * out.pointSize * 0.25f, 1.0f);

    // Fade in after spawn, out before death, and away when very close to the
    // camera (large blurry motes in front of the lens look like dust on glass).
    float fade = smoothstep(0.0f, 2.0f, age) * smoothstep(0.0f, 2.5f, life);
    fade *= smoothstep(0.8f, 2.2f, out.viewDistance);

    // Atmospheric aura: particles are lit by proximity to the organism and sink
    // into darkness farther out, so they describe the space AROUND the body
    // instead of filling the frame uniformly.
    float radius = length(world);
    fade *= 0.15f + 0.85f * exp(-max(radius - 1.6f, 0.0f) * 0.9f);
    fade *= exp(-max(out.viewDistance - 4.5f, 0.0f) * 0.45f);

    // Motion makes currents visible: faster particles glow a little more.
    float speed = length(particle.velocityAge.xyz);
    float motion = 0.55f + 0.45f * smoothstep(0.03f, 0.25f, speed);

    // Per-particle tint within the current palette's particle range.
    float tint = auralis_hash33(float3(float(index), 5.0f, 9.0f)).x * 0.5f + 0.5f;
    float3 color = mix(u.lighting.particleDeep, u.lighting.particlePale, tint * tint);
    out.color = color * fade * motion * sizeEnergy * 0.65f * u.particleBrightness;
    return out;
}

fragment half4 auralis_particleFragment(ParticleVertexOut in [[stage_in]],
                                        float2 pointCoord [[point_coord]],
                                        texture2d<float, access::read> sceneDepth [[texture(0)]]) {
    // Soft round sprite.
    float r2 = length_squared(pointCoord * 2.0f - 1.0f);
    if (r2 > 1.0f) { discard_fragment(); }
    float shape = exp(-r2 * 3.0f);

    // Soft occlusion: fade out as the particle approaches / passes behind the
    // organism's surface instead of popping.
    float surfaceDepth = sceneDepth.read(uint2(in.position.xy)).r;
    float occlusion = saturate((surfaceDepth - in.viewDistance) / 0.25f);

    float3 color = in.color * shape * occlusion;
    return half4(half3(color), 0.0h);   // additive blend: alpha unused
}
