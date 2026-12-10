// Procedural noise primitives for Metal.
//
// Everything here is ALU-only (no textures), deterministic, and periodic only
// at the 2^32 integer-hash scale, so there are no visible tiling repeats.

#ifndef AURALIS_NOISE_H
#define AURALIS_NOISE_H

#include <metal_stdlib>
using namespace metal;

/// Integer hash of a lattice point to a pseudo-random vector in [-1, 1]^3.
/// Uses multiply/xor mixing on uint (cheap on Apple GPUs, no sin() hashing,
/// which loses precision at large inputs).
inline float3 auralis_hash33(float3 cell) {
    uint3 q = uint3(int3(cell)) * uint3(1597334673u, 3812015801u, 2798796415u);
    q = (q.x ^ q.y ^ q.z) * uint3(1597334673u, 3812015801u, 2798796415u);
    return -1.0f + 2.0f * float3(q) * (1.0f / float(0xffffffffu));
}

/// 3D gradient (Perlin-style) noise. Output roughly in [-1, 1], zero-mean,
/// C2-continuous thanks to the quintic fade curve.
inline float auralis_gradientNoise(float3 p) {
    float3 i = floor(p);
    float3 f = p - i;
    float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);

    float n000 = dot(auralis_hash33(i + float3(0, 0, 0)), f - float3(0, 0, 0));
    float n100 = dot(auralis_hash33(i + float3(1, 0, 0)), f - float3(1, 0, 0));
    float n010 = dot(auralis_hash33(i + float3(0, 1, 0)), f - float3(0, 1, 0));
    float n110 = dot(auralis_hash33(i + float3(1, 1, 0)), f - float3(1, 1, 0));
    float n001 = dot(auralis_hash33(i + float3(0, 0, 1)), f - float3(0, 0, 1));
    float n101 = dot(auralis_hash33(i + float3(1, 0, 1)), f - float3(1, 0, 1));
    float n011 = dot(auralis_hash33(i + float3(0, 1, 1)), f - float3(0, 1, 1));
    float n111 = dot(auralis_hash33(i + float3(1, 1, 1)), f - float3(1, 1, 1));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);
    float nxy0 = mix(nx00, nx10, u.y);
    float nxy1 = mix(nx01, nx11, u.y);
    return 1.6f * mix(nxy0, nxy1, u.z);
}

/// Vector-valued 3D value noise: three independent channels from ONE lattice
/// pass (8 hashes total instead of 24 for three scalar gradient noises).
/// Lower quality than gradient noise, which is fine for low-frequency domain
/// warping where only smooth large-scale flow is needed. Output in [-1, 1]^3.
inline float3 auralis_valueNoise3(float3 p) {
    float3 i = floor(p);
    float3 f = p - i;
    float3 u = f * f * (3.0f - 2.0f * f);
    float3 a = mix(auralis_hash33(i + float3(0, 0, 0)), auralis_hash33(i + float3(1, 0, 0)), u.x);
    float3 b = mix(auralis_hash33(i + float3(0, 1, 0)), auralis_hash33(i + float3(1, 1, 0)), u.x);
    float3 c = mix(auralis_hash33(i + float3(0, 0, 1)), auralis_hash33(i + float3(1, 0, 1)), u.x);
    float3 d = mix(auralis_hash33(i + float3(0, 1, 1)), auralis_hash33(i + float3(1, 1, 1)), u.x);
    return mix(mix(a, b, u.y), mix(c, d, u.y), u.z);
}

// MARK: - Periodic (tileable) variants, used only to bake noise textures

/// Wraps a lattice cell into [0, period) so the noise repeats seamlessly.
inline float3 auralis_wrapCell(float3 cell, float period) {
    return cell - period * floor(cell / period);
}

/// Like `auralis_valueNoise3`, but periodic with `period` cells on every axis.
inline float3 auralis_valueNoise3Periodic(float3 p, float period) {
    float3 i = floor(p);
    float3 f = p - i;
    float3 u = f * f * (3.0f - 2.0f * f);
    #define H(o) auralis_hash33(auralis_wrapCell(i + float3 o, period))
    float3 a = mix(H((0, 0, 0)), H((1, 0, 0)), u.x);
    float3 b = mix(H((0, 1, 0)), H((1, 1, 0)), u.x);
    float3 c = mix(H((0, 0, 1)), H((1, 0, 1)), u.x);
    float3 d = mix(H((0, 1, 1)), H((1, 1, 1)), u.x);
    #undef H
    return mix(mix(a, b, u.y), mix(c, d, u.y), u.z);
}

/// Like `auralis_gradientNoise`, but periodic with `period` cells on every axis.
inline float auralis_gradientNoisePeriodic(float3 p, float period) {
    float3 i = floor(p);
    float3 f = p - i;
    float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    #define G(o) dot(auralis_hash33(auralis_wrapCell(i + float3 o, period)), f - float3 o)
    float nxy0 = mix(mix(G((0, 0, 0)), G((1, 0, 0)), u.x), mix(G((0, 1, 0)), G((1, 1, 0)), u.x), u.y);
    float nxy1 = mix(mix(G((0, 0, 1)), G((1, 0, 1)), u.x), mix(G((0, 1, 1)), G((1, 1, 1)), u.x), u.y);
    #undef G
    return 1.6f * mix(nxy0, nxy1, u.z);
}

/// Fractal Brownian motion: `octaves` layers of gradient noise, each at double
/// frequency / ~half amplitude. A rotation between octaves breaks up the
/// axis-aligned grid structure that plain lattice noise shows when stacked.
inline float auralis_fbm(float3 p, int octaves) {
    const float3x3 rotation = float3x3(float3( 0.00f,  0.80f,  0.60f),
                                       float3(-0.80f,  0.36f, -0.48f),
                                       float3(-0.60f, -0.48f,  0.64f));
    float sum = 0.0f;
    float amplitude = 0.5f;
    for (int octave = 0; octave < octaves; ++octave) {
        sum += amplitude * auralis_gradientNoise(p);
        p = rotation * p * 2.02f;
        amplitude *= 0.5f;
    }
    return sum;
}

/// Polynomial smooth minimum (Inigo Quilez). Blends two distance fields with a
/// rounded "fillet" of radius ~k: the metaball-like merging of organic lobes.
inline float auralis_smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0f) / k;
    return min(a, b) - h * h * k * 0.25f;
}

/// Cosine colour palette (Inigo Quilez): a + b * cos(2π(c·t + d)).
/// Used for thin-film-like iridescent hue shifts.
inline float3 auralis_palette(float t, float3 a, float3 b, float3 c, float3 d) {
    return a + b * cos(6.28318f * (c * t + d));
}

#endif
