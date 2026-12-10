# Development log

## 2026-12-10: Phase 1, native foundation

### Environment
- **Mac:** M1 MacBook Air (7-core GPU, Metal 4 capable), 8 GB memory, built-in 2560×1600 Retina panel shown as 1440×900 points
- **Software:** macOS 26.7.3, Xcode 27.2 (27B52), Swift 6.4.2, macOS 27.2 SDK, Metal Toolchain 27B47

### Implemented
- An Xcode project with an app target and a test target, plus a shared scheme
- A SwiftUI menu bar app (`LSUIElement`) with Enable/Disable, Pause/Resume, live status, FPS/GPU readout and Quit
- `WorldSimulation`: world time that doesn't count paused time and clamps long gaps, with deterministic seeding
- `AutonomousCameraRig`: bounded, non-repeating camera drift
- `RenderContext`, `OrganicPass`, `MetalRenderer`, `AuralisMetalView` (reduced-resolution drawable)
- `Organic.metal`: the SDF organism (smooth-union lobes, domain warp, fBm detail), wrapped diffuse lighting, iridescent fresnel rim, back-light transmission, a one-sample ambient-occlusion approximation, depth fog, a glow halo, ACES tone mapping and dithering
- `DesktopWindow` and `DesktopManager`: a desktop-level click-through window; pauses when covered or when displays sleep; re-fits on screen changes
- `PerformanceMonitor`, which logs performance every 10 seconds

### Verification
- **Build:** Debug and Release succeed with no Swift or Metal warnings.
- **Tests:** 17 of 17 pass. They cover:
  - simulation timing and clamping
  - pause behaviour
  - determinism
  - camera continuity and basis math
  - the Swift/Metal uniform layout (96 bytes)
  - pipeline creation
  - offscreen GPU renders showing the organism is visible, the background is dark, the image changes over time, and identical time gives identical output
- **Live run:**
  - The window order was confirmed as Finder icons, then AURALIS, then wallpaper.
  - A screenshot shows the organism behind the desktop icons, with the menu bar, Dock and windows above it.
  - The logs show the renderer going idle while the window was covered and resuming afterwards.

### Measurements (Release build, live on the desktop)

| Render size | GPU ms/frame | GPU utilization | CPU | Memory |
|---|---|---|---|---|
| 1440×900 (scale 0.5, 72 steps) | 13–17 | 42–72% | ~3% | ~60 MB |
| 1080×675 (scale 0.375, 56 steps), now the default | ~9.5 | ~40% (idle baseline ~8%) | 3.5–4.5% | ~60 MB |

Offscreen shader optimization (single frame at 1440×900): the first version took 21–25 ms. After switching the warp to a single vector-noise call, using 2 detail octaves and skipping detail far from the surface, it took about 10 ms.

### Known issues and open items
1. **GPU cost is still high for a wallpaper** (about 30% of GPU busy time above the idle baseline). Candidates for Phase 6: cone marching or a low-resolution depth pre-pass, temporal reprojection, caching noise in a 3D texture, adaptive frame rate. Power draw hasn't been measured because that needs `sudo powermetrics`.
2. **Faint ripple lines in the glow halo,** because the glow is estimated at discrete steps along each ray. To fix in Phase 2's atmosphere work.
3. **Composition:** the organism often fills the centre of the screen behind desktop icons. Phase 2 composition rules should place structures with depth layering and keep icon areas calm.
4. **Not yet checked by clicking:** the Pause/Resume and Enable/Disable menu items, sleep/wake, resolution changes, Spaces and Mission Control.
5. **On the first launch the window was reported off-screen;** after relaunching it was on screen. The cause isn't confirmed. Possibly startup timing, or missing screen-recording permission hiding window details from the inspection tool. Watch for it.
6. **Ad-hoc signing will make capture permissions reset on every build** (TD-007). Switch to an Apple Development certificate before Phase 3.

### Next: Phase 2 (generative environment)
Multiple organic structures at different depths, GPU particles driven by curl noise, a volumetric atmosphere, a material system, and composition rules.

## Phase 2 plan: generative environment

Phase 2 is split into milestones. Each one is built, tested and seen running before the next starts.

| # | Milestone | Content |
|---|---|---|
| 2.1 | Rendering pipeline | HDR scene target + depth, separate particle and post passes, bloom, tone mapping moved to the end, smoother glow |
| 2.2 | GPU particles | Compute-shader particles: curl-noise flow, pushed away from and swirling around the organism, depth-aware soft particles |
| 2.3 | Environment composition | Several structures at different depths and scales, laid out on the CPU by a `WorldGenerator`, appearing and fading slowly |
| 2.4 | Materials and lighting | A material per structure, a slowly changing colour palette, a lighting rig |
| 2.5 | Atmosphere | Noise-shaped fog volume and light-scattering approximations |
| 2.6 | Camera and composition rules | Framing that keeps desktop-icon areas calm; smarter camera paths |
| 2.7 | Tuning | Profiling and visual review across long runs |

GPU budget for Phase 2 (M1, 1080×675): stay at or below about 10 ms of GPU time per frame at 30 FPS.

## 2026-12-10: Milestones 2.1 (rendering pipeline) and 2.2 (GPU particles)

### Implemented
- **Frame pipeline (`FrameRenderer`),** in this order:
  1. particle simulation (compute)
  2. scene ray-march into an HDR colour target and a depth target (distance along the ray)
  3. additive particle sprites, faded against scene depth
  4. bloom: bright-pass at quarter resolution, then an `MPSImageGaussianBlur`
  5. composite: exposure, vignette, ACES tone mapping and dithering into the drawable
- **Shaders split into shared headers:** `Common.h`, `Organism.h` (the organism's distance function, used by both the ray-marcher and the particles), and separate files for the full-screen vertex shader, the scene, particles and post-processing.
- **Glow halo is now integrated along the ray** (density × step length). This fixes Phase 1 known issue #2: the ripple lines are gone in rendered frames.
- **Grazing rays that run out of steps just short of the surface now count as hits.** This removes dark "crack" lines inside the silhouette caused by the 56-step limit.
- **GPU particles:** 24,000 particles in a GPU-only buffer.
  - Motion: inertia-smoothed curl-noise flow, pushed away from and swirling around the organism's surface, and gently pulled back if they drift too far.
  - Look: lit by closeness to the organism (an aura, not a starfield), sized by depth while keeping their total light constant, brightened by speed, and tinted in the scene palette.
- **New visual parameters in `EnvironmentState`:** particle flow and brightness, exposure, bloom strength, vignette, and the per-frame time step.

### Tests: 21 of 21 pass
New tests:
- byte-size guards for `FrameUniforms` (176), `Particle` (32) and `PostUniforms` (32)
- the particle camera projection agrees with the ray-marcher's rays (3 points)
- particles stay finite, inside radius 6 and moving over 10 simulated seconds
- full-pipeline renders (visibility, dark corners averaged over 12×12 patches, animation, determinism)

Bug found by the tests and fixed: particles could overshoot the radius limit, because the bounds check used the position from before the move.

### Visual iteration
- **First particle version:** read as a bright starfield, which breaks the "atmosphere, not dominant" rule.
- **Second version:** too faint.
- **Final:** a dim aura around the body, with visible flow currents.

### Measurements (1080×675)

| Configuration | Offscreen GPU (full clock) | Live GPU | Live GPU utilization | Live CPU | Memory |
|---|---|---|---|---|---|
| Phase 1 (single pass) | ~5.7 ms | ~9.5 ms | ~40% | ~4% | ~60 MB |
| Milestones 2.1 + 2.2 | ~8.5 ms | ~13.5 ms (10–11 ms when partly covered) | ~60% | ~6% | ~61 MB |

Cost breakdown, offscreen:
- scene ray-march: about 7.3 ms
- particles (24,000): about 0.4 ms
- background, bloom and composite: about 0.9 ms

Things tried that didn't help:
- Larger steps far from the surface: no change, so I reverted it.
- Fewer maximum steps: 48 steps gave the same cost (8.5 ms), 40 gave 8.2 ms, and 32 was slower (9.0 ms, because more rays take the near-miss path and get shaded).

The cost is in each distance evaluation (noise-heavy) multiplied by the number of pixels.

### Known issues
1. **Live GPU time is about 13.5 ms, over my Phase 2 target of about 10 ms.** Options that need a design decision:
   - precompute noise into a 3D texture (risk: visible facets in lighting from trilinear interpolation)
   - ray-march at a lower rate and reproject between frames
   - adaptive frame rate or render scale
   - a lower default render scale
2. **No live desktop screenshot of milestone 2.2:** the chat window covered the desktop. The visuals were checked through offscreen renders of the same pipeline.
3. Still to come in Phase 2: multiple structures (2.3), materials (2.4), atmosphere volume (2.5), composition rules (2.6).

## 2026-12-10: Optimization, baked noise textures (TD-012)

**Goal:** bring live GPU time under the Phase 2 target of about 10 ms before milestone 2.3 adds more geometry.

### What was done
- **Two tileable noise textures, computed once at startup on the GPU:**
  - warp field: vector value noise, 64³ `rgba16Float`, 2 MB
  - detail field: gradient noise, 128³ `r16Float`, 4 MB
  - Both use periodic hashes, so they repeat seamlessly; the period is larger than the visible structure.
- **The organism's distance function now has two modes of the same function:**
  - **Fast:** texture lookups, used by the ray-march loop, occlusion and particles.
  - **Precise:** analytic noise from the same periodic functions, used only for the shading normals (4 evaluations per lit pixel).

### Iterations (offscreen, full GPU clock, 1080×675)

| Variant | GPU / frame | Image |
|---|---|---|
| Before (all analytic) | 8.5 ms | clean |
| All texture (marching and normals) | 2.8 ms | **visible faceting:** crosshatching and blocky highlights |
| Analytic warp + texture detail | 5.0 ms | blocky highlights |
| Texture warp + analytic detail | 5.6 ms | faint crosshatching up close |
| **Textures for marching, analytic for normals (chosen)** | **3.6 ms** | clean, matches the original quality |

Cause of the faceting: hardware trilinear filtering is piecewise-linear, and its weight precision is limited. Lighting depends on the slope of the surface, which exposes both.

### Live result (desktop, Release, chat window partly covering the desktop in both runs)

| | GPU / frame | GPU utilization | CPU | Memory |
|---|---|---|---|---|
| Before | ~13.5 ms | ~60% | ~6% | ~61 MB |
| **After** | **~7.0 ms** | **~26%** | ~5–6% | ~64 MB |

This is now under the Phase 2 target, and cheaper than the Phase 1 single-pass renderer (9.5 ms), even though it adds particles and bloom.

### Tests: 23 of 23 pass
New tests check that the noise bake runs, its values stay in range, and the textures tile seamlessly on all three axes (the step across the wrap boundary is comparable to an interior step).

### Notes
- The organism's exact shape changed slightly: the tileable noise gives a different but statistically equivalent pattern. Motion and character are unchanged.
- A faint dark curve inside the body sometimes appears (seen at t=140). It was already present before this change. To look at in 2.4 (materials and lighting).
