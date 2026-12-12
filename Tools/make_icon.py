#!/usr/bin/env python3
"""Draws the AURALIS app icon (a glowing organism) and the menu bar mark.

Usage: python3 Tools/make_icon.py <output-dir>
Writes icon_1024.png (full-bleed macOS icon with its rounded-square body)
and menubar_{18,36}.png (template silhouettes). Deterministic: no randomness.
Needs numpy and Pillow.
"""
import math
import sys

import numpy as np
from PIL import Image, ImageFilter

S = 1024


def lobes(theta, phase=0.0):
    """Smooth organic outline: a few low-frequency lobes, like the organism."""
    return (0.075 * np.sin(3 * theta + 0.6 + phase)
            + 0.045 * np.sin(5 * theta + 2.1 + phase)
            + 0.025 * np.sin(8 * theta + 4.0 + phase)
            + 0.012 * np.sin(13 * theta + 1.3 + phase))


def smooth_noise(size, cells, seed):
    """Deterministic smooth value noise in -1…1 (a seeded grid, upsampled bicubically)."""
    grid = np.random.default_rng(seed).random((cells, cells))
    img = Image.fromarray(grid.astype(np.float32)).resize((size, size), Image.BICUBIC)   # float: no banding
    return np.asarray(img, dtype=np.float64) * 2 - 1


def organism_field(size, radius, centre=(0.5, 0.52)):
    """Returns (inside 0…1 with soft edge, height 0…1, dx, dy) on a size² grid."""
    y, x = np.mgrid[0:size, 0:size].astype(np.float64)
    u = (x / size - centre[0])
    v = (y / size - centre[1])
    r = np.hypot(u, v)
    theta = np.arctan2(v, u)
    edge = radius * (1 + lobes(theta))
    d = r / edge                                   # 1 at the outline
    aa = 1.5 / (size * radius)
    inside = np.clip((1 - d) / aa + 0.5, 0, 1)
    height = np.sqrt(np.clip(1 - d * d, 0, 1))     # dome
    # Soft, irregular skin relief from smooth noise (no regular pattern).
    height = np.clip(height + 0.035 * smooth_noise(size, 9, seed=7) + 0.02 * smooth_noise(size, 23, seed=11), 0, 1)
    gy, gx = np.gradient(height)
    return inside, height, gx * size * radius * 0.5, gy * size * radius * 0.5, d


def squircle_mask(size, body=824, radius=185):
    """The macOS icon body: a rounded square centred in the canvas."""
    y, x = np.mgrid[0:size, 0:size].astype(np.float64) + 0.5
    half = body / 2
    qx = np.abs(x - size / 2) - (half - radius)
    qy = np.abs(y - size / 2) - (half - radius)
    outside = np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - radius
    return np.clip(0.5 - outside, 0, 1)


def mix(a, b, t):
    t = np.asarray(t)[..., None]
    return a * (1 - t) + b * t


def icon():
    y, x = np.mgrid[0:S, 0:S].astype(np.float64)
    # Background: deep night blue with a faint violet bloom behind the subject.
    bg_dist = np.hypot(x / S - 0.5, y / S - 0.55)
    deep = np.array([0.020, 0.025, 0.060])
    mid = np.array([0.075, 0.050, 0.150])
    rgb = mix(mid, deep, np.clip(bg_dist / 0.55, 0, 1) ** 0.8)

    inside, height, gx, gy, d = organism_field(S, 0.27)

    # Halo: blurred silhouette in cyan-violet behind the body.
    halo_src = Image.fromarray((inside * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(70))
    halo = np.asarray(halo_src, dtype=np.float64) / 255
    halo_wide = np.asarray(Image.fromarray((inside * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(160)),
                           dtype=np.float64) / 255
    rgb += halo[..., None] * np.array([0.10, 0.45, 0.65]) * 0.9
    rgb += halo_wide[..., None] * np.array([0.35, 0.15, 0.60]) * 0.5

    # Body shading: normal from the dome, key light from top-left.
    n = np.stack([-gx, -gy, np.ones_like(gx)], axis=-1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    light = np.array([-0.45, -0.55, 0.70]); light /= np.linalg.norm(light)
    diffuse = np.clip((n * light).sum(-1), 0, 1)
    view = np.array([0, 0, 1.0])
    half = light + view; half /= np.linalg.norm(half)
    spec = np.clip((n * half).sum(-1), 0, 1) ** 60
    fresnel = (1 - np.clip(n[..., 2], 0, 1)) ** 2.2

    # Colour: violet-magenta skin, teal toward the rim, warm inner light.
    skin_core = np.array([0.42, 0.16, 0.62])
    skin_rim = np.array([0.10, 0.70, 0.85])
    body = mix(skin_core, skin_rim, np.clip(d, 0, 1) ** 2.5)
    body = body * (0.35 + 0.75 * diffuse[..., None])
    inner = np.clip(1 - d / 0.75, 0, 1) ** 1.6
    veil = 0.5 + 0.5 * smooth_noise(S, 6, seed=3)                       # uneven glow, like light through tissue
    body += (inner * (0.7 + 0.5 * veil))[..., None] * np.array([1.00, 0.50, 0.85]) * 0.9     # subsurface glow
    body += fresnel[..., None] * np.array([0.30, 0.95, 1.00]) * 1.1    # bioluminescent rim
    body += spec[..., None] * 0.9
    rgb = mix(rgb, body, inside)

    # A few drifting motes (fixed positions).
    for px, py, pr, glow in [(0.27, 0.30, 7, 0.9), (0.76, 0.27, 5, 0.7), (0.80, 0.70, 8, 0.8),
                             (0.22, 0.74, 5, 0.6), (0.63, 0.83, 4, 0.5), (0.36, 0.17, 3, 0.5)]:
        dd = np.hypot(x - px * S, y - py * S)
        rgb += (np.exp(-(dd / pr) ** 2) * glow + np.exp(-(dd / (pr * 5)) ** 2) * 0.12)[..., None] \
            * np.array([0.55, 0.90, 1.00])

    # Filmic tone map and slight vignette inside the body.
    rgb = 1 - np.exp(-rgb * 1.25)
    rgb = np.clip(rgb, 0, 1) ** (1 / 1.1)

    mask = squircle_mask(S)
    alpha = mask
    out = np.dstack([rgb, alpha])
    img = Image.fromarray((out * 255 + 0.5).astype(np.uint8))

    # Soft drop shadow under the body, as macOS icons have.
    shadow = Image.fromarray((mask * 110).astype(np.uint8)).filter(ImageFilter.GaussianBlur(14))
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow_layer = Image.new("RGBA", (S, S), (0, 0, 0, 255))
    shadow_layer.putalpha(shadow)
    canvas.alpha_composite(shadow_layer, (0, 10))
    canvas.alpha_composite(img)
    return canvas


def menubar(size):
    """Template mark: the organism's outline as a ring with a glowing core."""
    big = size * 8
    y, x = np.mgrid[0:big, 0:big].astype(np.float64)
    u = x / big - 0.5
    v = y / big - 0.5
    r = np.hypot(u, v)
    theta = np.arctan2(v, u)
    edge = 0.40 * (1 + 1.2 * lobes(theta))
    ring = np.clip(1 - np.abs(r - edge) / 0.045, 0, 1)
    ring = (ring > 0).astype(np.float64)
    core = (r < 0.13 * (1 + lobes(theta, 1.0))).astype(np.float64)
    a = np.clip(ring + core, 0, 1)
    img = Image.fromarray((a * 255).astype(np.uint8)).resize((size, size), Image.LANCZOS)
    black = Image.new("RGBA", (size, size), (0, 0, 0, 255))
    black.putalpha(img)
    return black


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "."
    icon().save(f"{out}/icon_1024.png")
    for s in (18, 36):
        menubar(s).save(f"{out}/menubar_{s}.png")
    print("written to", out)
