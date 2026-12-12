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
3. Still to come in Phase 2: multiple structures (2.3, done below), materials (2.4), atmosphere volume (2.5), composition rules (2.6).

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

## 2026-12-10: Milestone 2.3, environment composition (TD-013)

### What was done
- **`WorldGenerator` (Engine):** lays out up to 7 structures as a pure function of seed and time.

  | Layer | Slots | Distance from origin | Scale | Life cycle |
  |---|---|---|---|---|
  | Anchor | 1 | 0 | 1 | permanent |
  | Satellites | 2 | 3.4–3.8, off the camera's elevation band | 0.22–0.30 | 260 / 335 s |
  | Middle | 2 | 9–11.5 | 0.70–0.95 | 310 / 395 s |
  | Distant | 2 | 21.5–27 | 1.6–2.2 | 430 / 530 s |

  - Slots emerge over about 40–80 s, live, dissolve, and then reappear elsewhere.
  - Each structure has its own seed (shape), clock phase (motion), lobe spread and detail level; distant forms get less surface detail.
- **Scene shader:**
  - The organism distance function now works on any placed and scaled structure; the anchor renders as before.
  - Structures are marched front to back inside their own bounding spheres, stopping at the first hit.
  - Halos are measured in each structure's local units and fade with atmosphere.
  - The normal step widens with distance, so far surfaces don't alias.
  - Fog density lowered from 0.12 to 0.065, so the distant layers read as dim silhouettes rather than vanishing. The anchor is slightly crisper as a result.
- **Particles:** they flow around every structure within reach, not just the anchor.

### Problems found and fixed during the milestone (measured against the previous commit, back to back)
1. **The first version cost ~7 ms offscreen even with only the anchor, against 3.6 ms before.**
   - A per-pixel insertion sort was removed and replaced by a CPU sort: no improvement on its own.
   - The real cause, confirmed by an experiment: the per-structure clock phase made the lobe orbits (16 sines) non-uniform, so they were re-evaluated at every ray step. Forcing a shared clock brought it back to 3.7 ms.
   - Fix: lobe positions computed on the CPU per frame. Anchor-only cost now matches the previous build within noise.
2. **A test showed lobe spread up to 1.15 pushes lobes to 3.36 units, beyond the bounding radius of 3,** which would clip surfaces flat. Spread is now capped at 1.
3. **A test showed the middle and distant layers' bounding spheres could intersect.** The layers are now separated by distance.

### Measurements (1080×675)

| | Offscreen (full clock) | Live GPU | GPU utilization | CPU | Memory |
|---|---|---|---|---|---|
| Before 2.3 (anchor only) | 3.4–3.8 ms | ~7.0 ms | ~26% | ~5–6% | ~64 MB |
| **2.3 (full world)** | **4.4 ms median, up to ~5.7 ms** with structures overlapping on screen | **7.5–8.4 ms** | **~30%** | ~6% | ~65 MB |

Still within the ~10 ms Phase 2 budget. The live run used a random session seed, so its structures differ from the offscreen ones.

### Tests: 32 of 32 pass (9 new)
- **Generator:**
  - the anchor is always present and first;
  - the layout is deterministic;
  - the life-cycle curve is correct;
  - nothing pops in, vanishes, or jumps: checked every 0.25 s over 2400 s for 6 seeds;
  - no structure's bounds reach the camera, and no two non-anchor structures overlap: checked every 1.5 s over 3000 s for 6 seeds.
- **Rendering:**
  - a structure at presence 0 leaves the frame bit-identical;
  - a present structure changes a plausible number of pixels;
  - structures are sorted near to far;
  - the lobe extent stays inside the bounding radius.

### Visual check (offscreen renders)
Up to four depth planes appear at once: anchor, satellites, a mid-distance form behind or beside it, and distant silhouettes in the haze. Satellites condense as small beads and grow into lobed forms.

### Known issues and limits
- **Not yet watched live over a full life cycle** (minutes) on the real desktop. The live check covered performance only.
- Structures often sit near the frame edges, where desktop icons are. Composition rules come in 2.6.
- Every structure uses the same material. Per-structure materials come in 2.4.
- In rare alignments the domain warp could push the anchor's surface slightly past its bounding radius. This predates 2.3 and hasn't been observed.
- The faint dark curve inside the body (noted earlier) remains, for 2.4.

## 2026-12-11: Milestone 2.4, materials and lighting (TD-014)

### What was done
- **`LightingCycle` (Engine):** a pure function of seed and time, like `WorldGenerator`.
  - **Five palette moods:** Abyss (the original look), Dusk, Grotto, Ember and Glacier. Each sets the key, fill and back-light colours, sky, haze, halo, particle tints, body colours, iridescent film phase and an emissive accent.
  - **Timing:** a mood holds for about 5 minutes, then crossfades over 110 s into the next. Consecutive moods always differ, and every mood appears within five segments.
  - **Key light:** orbits the world once every 25 minutes and rises and falls between 0.62 and 1.02 rad elevation (period ~16 min), so it always lights from above.
- **Material families:** each structure gets a family and a tint from `WorldGenerator`. They change only when its slot is reborn while invisible. The anchor is always pearl.

  | Family | Look | Most common in |
  |---|---|---|
  | Pearl | Soft, translucent, pearlescent sheen (the Phase 2 material) | Distant and middle layers; the anchor |
  | Glass | Dark clear body, glowing thin edges, sharp highlights, vivid film | Satellites |
  | Velvet | Dense and matte, deep terminator, soft grazing sheen | Distant layer |
  | Luminous | Translucent, with slowly drifting and pulsing bioluminescent veins | Satellites |

- **`Materials` (Rendering):** turns a family, a tint and the palette into a `SurfaceMaterial` (96 bytes), and the lighting state into `SceneLighting` (160 bytes, inside `FrameUniforms`).
- **Shaders:** one branch-free shading model covers every family; the CPU zeroes the terms a family doesn't use. The background, halo and particle colours now come from the palette.
- **Regression guard:** pearl under the Abyss mood reproduces the previous material constants exactly (tested).

### Problems found and fixed
1. **The "faint dark curve inside the body" (open since 2.2) had two causes:**
   - **AO contour.** The distance function skips surface detail when far from the coarse surface, and the bound it returns there is discontinuous. The one-sample ambient occlusion sits right at that threshold, so its contour showed as a dark line. AO now uses a smooth variant (`auralis_structureDistanceSmooth`), which costs no measurable time.
   - **Lobe-silhouette crease.** A debug render marking rays that ran out of steps showed rays grazing a front lobe creeping along its edge until the 56-step budget ran out, so the background showed through the crease behind it. Steps are now at least 0.003 × distance (about one pixel's footprint). The crease marks disappeared; the remaining exhausted rays are outer-silhouette misses, which correctly show the halo.
2. **First-pass materials:** velvet read as chalky (flat, low contrast), luminous patches looked like stickers, and glass was too close to pearl. Retuned: velvet has a deeper terminator, luminous uses thin veins with a soft aura, and glass gets a darker body plus thin-edge transmission.
3. **The Grotto mood's iridescence turned yellow-green;** its film phase was retuned toward teal.

### Measurements (1080×675)

| | Offscreen (full clock, 8 alternating runs) | Live GPU | GPU utilization | CPU | Memory |
|---|---|---|---|---|---|
| 2.3 | ~4.5 ms median | 7.5–8.4 ms | ~30% | ~6% | ~65 MB |
| **2.4** | **~4.9 ms median** | **8.1–8.4 ms** | **~33%** | ~6% | ~65 MB |

The extra ~0.3–0.4 ms is the richer per-pixel shading. Profiling ruled out the other suspects:
- the smooth AO: no change when reverted;
- the minimum step: no change when reverted;
- copying the larger structure record: passing it by `constant` reference (kept) helped only slightly.

This stays within the ~10 ms budget.

### Tests: 40 of 40 pass (8 new)
- **Lighting:**
  - deterministic;
  - continuous: no colour moves more than 0.004 and the key light no more than 0.002 rad per 0.25 s, over an hour for 6 seeds;
  - always in range: the key light is above the horizon and the sky stays dark;
  - moods always change between segments and all appear.
- **Generator:** a structure never changes material while visible (added to the no-pop test), and all families appear across seeds.
- **Rendering:**
  - every pair of families renders differently;
  - only luminous emits;
  - a palette change shifts the frame's colour balance;
  - pearl under Abyss equals the Phase 2 material;
  - layout guards for the new structs.

### Visual check
Offscreen renders of the anchor in each family, the world under each of the five moods, and the live cycle for seed 27.

### Known issues and limits
- **Not watched live over a mood crossfade or a full life cycle.** The live check covered performance only.
- Ember pairs warm light with a cool blue sheen. It's intentional contrast, but worth judging live.
- A faint, natural occlusion edge remains where a lobe overlaps another. It's geometry, not the step-budget artefact.
- Structures still often sit near the frame edges (2.6).

## 2026-12-11: Milestone 2.5, atmosphere (TD-015)

### What was done
- **Fog volume:** a noise-shaped fog replaces the uniform distance fog.
  - Mist banks (about 8 units across) drift slowly through the world, denser low down.
  - Density comes from the baked warp texture; its average matches the palette's density, so the depth layering of 2.3 is kept.
  - Each mood sets its own fog density and scattering strength, and density "breathes" ±20% over about 10 minutes.
- **Light scattering:**
  - The fog scatters the key light toward the camera (Henyey–Greenstein, g = 0.72). The glow gathers around the light's direction, tinted toward the mood's back-light colour.
  - When the light sits behind the organism, its silhouette gets a glowing corona.
- **Light shafts:** the central organism and the two satellite slots cast soft shadow columns into the fog.
  - Casters are chosen by slot, not by distance, so a shaft never switches off abruptly when the camera moves; each shadow's size follows presence.
  - Each pixel first tests whether its ray passes near a column at all, and only then does the per-sample shadow work.
- **Mist glow:** the fog's ambient light is the sky colour (so uniform fog matches the old look exactly) plus a faint glow of its own, which makes banks visible against the dark background.
- **Atmosphere pass:** a second full-screen draw inside the scene render pass applies fog, sky and halos.
  - It reads the ray-march's colour and depth with framebuffer fetch: no extra textures, and possible because the app builds for Apple silicon only.
  - The ray-march outputs black for misses and carries the halo amount in alpha.
  - New files: `Shaders/Atmosphere.metal` and `Shaders/Atmosphere.h`.
- **Banding:** fog samples are jittered with interleaved gradient noise that is fixed per pixel, so nothing shimmers.

### Problems found and fixed
1. **First version: the fog was invisible.** With the sky as ambient light, mist in shadow matched the background exactly. Added the faint mist glow, then halved it after it lifted the background corners from (0,1,9) to (20,25,35).
2. **Scattering greyed the frame.** A broad phase function with a white key washed the whole frame. A narrower forward lobe and palette-tinted scattering fixed it.
3. **Cost.** The first version cost about +4 ms offscreen; the target was +1 ms or less.

   | Change | Effect |
   |---|---|
   | Shadow loop over every structure at every sample (≈3.5 ms) replaced by 3 CPU-chosen casters with cheap math | Large saving |
   | Per-pixel culling of casters | ≈ −0.15 ms |
   | Sample count proportional to fog span (~1 per 7 units, 1–8) | ≈ −0.5 ms; the organism, which fills much of the screen, now needs 1–2 samples instead of 8 |
   | Fewer samples per ray (6 instead of 8) | Nothing measurable; kept 8 |

   Final: about +0.4 ms offscreen against 2.4.
4. **Measurement mistakes, recorded so they aren't repeated:**
   - The live copy of the app shares the GPU and made A/B results meaningless. It must be stopped while profiling.
   - The scratch render and profile tools compile the Swift renderer in. After changing a pass's Swift code, they must be rebuilt, or they keep issuing the old draws. A stale tool briefly made the atmosphere pass look free.
   - Offscreen timings are now the minimum of 6 runs.
5. **Shaft continuity.** Casters were first the three nearest structures, so a shaft could vanish when the near-to-far order changed. They are now fixed by slot.

### Measurements (1080×675)

| | Offscreen (full clock, minimum of 6) | Live GPU | GPU utilization |
|---|---|---|---|
| 2.4 | 4.6–4.8 ms | 8.1–8.4 ms | ~33% |
| 2.5, fixed 8 samples (intermediate) | ~5.6 ms | 9.0–10.4 ms (two sessions) | ~40–45% |
| **2.5, final** | **~5.1 ms** | **8.85 ms (one 10 s sample, see below)** | n/a |

The final build's live run idled after 10 seconds, because the desktop became covered (`visible=false` in the log; likely the lock screen at 2 a.m.). That is auto-idle working as designed, but it means the live figure is a single sample. Measure again in a normal session.

### Tests: 43 of 43 pass (3 new, 2 extended)
- **Rendering:**
  - denser fog hides a distant form (fewer than half the pixels it changes under thin fog);
  - scattering brightens the frame, more toward the light;
  - shadow casters are the anchor and the satellites by slot, with radius following presence;
  - layout guards: `SceneLighting` 224 bytes, `FrameUniforms` 416.
- **Lighting:** fog density and scattering change continuously and stay in range.

### Visual check
- Offscreen renders under all moods, with normal and exaggerated scattering.
- With exaggerated scattering and backlight, shaft wedges fan out from behind the organism. At normal strength they're subtle.
- The 8-sample and adaptive versions look identical.

### Known issues and limits
- **The final build's live cost needs re-measuring** (see above). The intermediate 8-sample build reached 10.4 ms in one session; the final build is ~0.5 ms cheaper offscreen.
- Live GPU time headroom against the ~10 ms budget is small. If needed in 2.7 (or Phase 6): evaluate fog at half resolution with depth-aware upsampling.
- Shafts are clear only when the light is behind or beside a structure, which is rare with the light usually above the frame. This is by design (calm), but worth judging live.
- With exaggerated scattering, faint arcs from the sample spacing are visible. They aren't visible at the shipped strengths.
- The mist banks are subtle at desktop scale.

## 2026-12-11: Milestone 2.6, camera and composition (TD-016)

### What was done
- **Composition layout** (`Engine/CompositionLayout.swift`, new): calm zones as normalized rectangles, and the subject position (the centre of the open area between side bands and bars, clamped to ±0.35 NDC). Pure and tested.
- **Desktop measurement** (`Desktop/DesktopLayoutReader.swift`, new):
  - menu bar and Dock exactly from `frame` minus `visibleFrame` (the Dock on any side);
  - an icon band of two columns on the right, sized from Finder's `DesktopViewSettings` (this Mac: icon 60, grid 24 → 226 pt), with defaults when unreadable;
  - the Stage Manager strip (190 pt) when `com.apple.WindowManager GloballyEnabled` is set (undocumented, best effort).
  - `DesktopManager` sets it when the window is shown and on every screen-parameter change.
- **Camera** (`Rendering/Camera.swift`):
  - aims so the anchor lands on the framing point (exact, through two projection corrections), plus a slow ±0.05 wander;
  - framing eases toward a new layout over about 4 s, and applies instantly before the first frame;
  - orbit speed swells and ebbs (lingering ↔ slow sweep, period about 12 minutes);
  - a framing dolly keeps the organism within about 60% of the frame height when its lobes spread or one swings toward the lens;
  - distance range 5.1–6.0 (base 5.3 ± 0.2, plus a push of up to 0.5).
- **Calm zones in the composite** (`Post.metal`, `PostProcessPass.swift`, `ShaderTypes.h`): up to 4 feathered rectangles. Inside them, bright content is compressed, desaturated and slightly dimmed.

### Problems found and fixed
1. **The first calm treatment read as boxes.** Dimming everything by 40% darkened the background visibly at the zone edges. It now mostly compresses bright content (`c / (1 + 3c)`), dims by only 12%, and the feather widened from 4% to 9% of the width.
2. **The organism overfilled the frame** at some moments (t = 300 s, 640 s), with a lobe close to the lens. A first rule scaled distance with the lobes' total reach; it didn't help, because the problem was nearness, not size. Replaced by a projected-extent rule: for each lobe sphere, the distance needed to keep it within 62% of the half-height.
3. **Aiming error at large offsets.** The small-angle aim missed by more than 0.09 NDC at a framing of (0.3, −0.2), found by a new test. Fixed with two correction steps against the measured projection.
4. **Measurement:** one run with the laptop layout read 7.46 ms. Repeated runs with each part isolated gave 4.7–5.4 ms, so it was an outlier (GPU clock).

### Measurements (1080×675, offscreen, full clock, minimum of 6)

| | GPU |
|---|---|
| 2.5 (HEAD `177ca37`) | 5.36–5.45 ms |
| 2.6, no calm zones, centred | 4.52–4.72 ms |
| 2.6, laptop calm zones only | 4.84 ms |
| 2.6, laptop framing only | 5.43 ms |
| 2.6, laptop zones and framing | 4.83 ms |

- The calm mask costs about +0.1 ms.
- 2.6 is cheaper than 2.5 overall because the camera sits a little farther back on average, so the forms cover fewer pixels.
- Reframing changes what is in view; its effect (±0.5 ms) is about the size of the run-to-run noise.

**Live:** not measured. The app went idle 9 s after launch (`visible=false`: desktop covered or screen locked), as in 2.5. On this Mac the layout logged 4 calm zones, icon band 226 pt and Stage Manager strip 190 pt. The subject sits at (−0.02, 0.03), because the strip on the left and the icons on the right nearly balance.

### Tests: 54 of 54 pass (11 new, 2 changed)
- **Composition:**
  - zones from a bottom-Dock screen;
  - subject placement;
  - left Dock and Stage Manager;
  - degenerate inputs;
  - icon-band limits;
  - eased framing without jumps.
- **Camera:**
  - the anchor stays within the wander of the framing point for 24 h at three framings;
  - the framing push is bounded (≤ 6.0) and smooth;
  - the orbit both lingers and sweeps;
  - the distance shell tightened to 5.1–6.0.
- **Rendering:**
  - a calm zone quiets its region and leaves pixels beyond the feather unchanged;
  - zones map to shader rectangles;
  - `PostUniforms` layout is 112 bytes.

### Visual check
- Offscreen renders of 6 moments with the laptop layout:
  - the organism sits left of the icon band in every frame and no longer overfills it;
  - the zones aren't visible as shapes; bright forms passing into them are softened.

### Known issues and limits
- **The icon band is an estimate.** Icons placed elsewhere, or more than two columns of them, aren't covered. Exact positions need Accessibility (Phase 5).
- **Stage Manager detection uses an undocumented key**, and with Stage Manager's "hide desktop items" setting the icon band may be unnecessary.
- **Only the main screen is composed** (Phase 5: per display).
- **Live cost of 2.5 and 2.6 is still unmeasured** in a session where the desktop stays visible.
- The framing dolly reads the anchor's lobe orbits on the CPU every frame (5 spheres): negligible, but it duplicates the renderer's lobe formula through `FrameRenderer.organismLobes`.

## 2026-12-11: Milestone 2.7, tuning (TD-017). Phase 2 complete

### Live measurement (finally a clean one)
- 2.6 build, 2 minutes on the visible desktop: 30.0 FPS, GPU 8.3–9.2 ms.
- 2.7 build, 1 minute: 30.0 FPS, GPU 6.8–8.0 ms, CPU ~6%, ~30 MB.
- GPU utilization: 44–48% while running and 18–19% with the app paused, so the app accounts for about 28 points.

### Long-run review
- **Tool:** a scratch "survey" tool renders the world exactly as the app seeds it (laptop layout) every 3 minutes over 3 hours of world time, for two seeds. It records:
  - GPU time;
  - brightness statistics (mean, 99th percentile, blown and near-black pixels);
  - coverage, calm-zone vs open-area brightness, and how many structures are visible;
  - a contact sheet.
- **Results:**
  - no blown highlights (0% of pixels above 235 in all 122 samples);
  - no empty or overfilled frames;
  - all five moods distinct;
  - calm zones about 4.5× darker than the open area on average (11.6 vs 53).
- **Finding: monotony.** Almost every frame was the same close portrait of one organism. The layered world (TD-013) rarely showed. Addressed below.

### Profiling
1. **The survey's spikes (up to 10.6 ms) were not real.** Re-timing those exact frames gave 5–6 ms. Timings were drifting with the GPU clock.
2. **Live-like pacing.** Running the tool paced at 30 FPS reproduced the live figure (8.5–9.9 ms). Over 3 hours for both seeds: median 9.2–9.5 ms, p90 10.4, max 10.75. That looked like about 20% of frames over the 10 ms budget.
3. **But live milliseconds don't measure work.** With fewer pixels the paced figure didn't drop, because the GPU lowers its clock to match. Even back-to-back timings were clock-affected. See TD-017. Saturated throughput is stable to about 2% and proportional to pixels:

   | Width | Throughput |
   |---|---|
   | 1080 px | 5.9 ms |
   | 960 px | 4.9 ms |
   | 540 px | 1.9 ms |

4. **Where the work goes** (throughput, alternating A/B, 3 states):
   - ray-march about 50%;
   - surface shading 32%, of which analytic normals are 20%;
   - fog integral 13%;
   - particles and post about 5%.
5. **March statistics** (per-pixel debug readback):
   - 60–73% of pixels lie inside a bounding sphere (the anchor's covers the whole screen at this camera distance), miss, and march about 10 steps; that is 67–78% of all steps;
   - hits average 11–16 steps;
   - only 0.2–0.3% of pixels reach the 56-step cap.
6. **Optimizations tried:**

   | Change | Throughput | Verdict |
   |---|---|---|
   | Normals from baked textures | −17% (first, noisy method) | Rejected: visible streaks and faceting in highlights (TD-012 confirmed) |
   | Normals: baked warp, analytic detail | −6.8% | Rejected: fine streaks in highlights |
   | Normals: analytic warp, baked detail | −6% (noisy method) | Rejected: streaks |
   | Longer steps far from surfaces (0.9 instead of 0.72) | −3.5% | Not worth the overshoot risk |
   | Step cap 40 or 32 | Within noise | No |
   | Film and vein patterns from the baked texture | −1.3% | Within noise, reverted |

   **No safe optimization is worth taking.** The work, 2.4–3.9 ms per frame at full clock, is well within the frame. Half-resolution fog (at most −13%) stays in reserve for Phase 6.

### Tuning: wide passages
- About every 17 minutes the lens slowly opens, by up to 0.32 rad over several minutes; the change rate is below 0.002 rad/s, so it doesn't read as a zoom.
  - The organism shrinks to about 64% of its usual size, and the space and structures around it show.
  - The framing dolly keeps using the resting lens, so the camera doesn't move in to compensate.
- Throughput is about 25% lower during wide passages (fewer surface pixels) and unchanged otherwise:

  | State | 2.6 | 2.7 |
  |---|---|---|
  | seed 27, 9570 s | 3.90 ms | 3.75 ms |
  | seed 4711, 4530 s | 3.62 ms | 2.86 ms |
  | seed 27, 30 s | 3.57 ms | 2.69 ms |
  | seed 27, 2166 s (peak) | 3.35 ms | 2.45 ms |
  | seed 27, 5256 s (peak) | 3.30 ms | 2.46 ms |

### Tests: 55 of 55 pass (1 new)
- The lens stays within its range, changes by less than 0.0021 rad/s, is wide 10–40% of the time, and reaches the renderer through `CameraState`.

### Known issues and limits (carried into Phase 3)
- **Middle-layer structures are still seldom prominent.** Wide passages help, but the world mostly reads as "one organism and companions". Worth revisiting when audio (Phase 3/4) starts to steer the composition.
- **Still not watched live for long:** full mood crossfades, structure life cycles, and Pause/Resume and display-sleep handling.
- Measurements use the throughput method (TD-017). Live figures depend on the clock and are a health check only.

## Phase 3 plan: audio capture and analysis

Success criterion (spec): the app shows reliable, real-time audio feature measurements. Audio does not drive the world yet (that is Phase 4).

| # | Milestone | Content |
|---|---|---|
| 3.1 | Analysis core | `FFTProcessor` (vDSP), `AudioAnalyzer` (6 bands, RMS, peak, centroid, flux, onset strength, energy variation, dynamic range), `AudioSmoothing` (exponential smoothing, attack/release envelopes, response curves, transient detection). Source-independent; tested with synthetic signals only. |
| 3.2 | Capture | An `AudioSource` boundary, the system-audio capture implementation, permission handling (first request, denial, recovery), analysis off the main thread, and a thread-safe feature snapshot for readers. |
| 3.3 | Debug tools | `AudioDebugView` (SwiftUI window from the menu bar: live band meters and feature traces), audio status in the menu, feature logging. |
| 3.4 | Verification | Real-time checks with permitted test sources (generated test tones and audio the owner has rights to), latency and CPU measurement, long runs, permission denial and recovery tests. |

**Permitted inputs and uses.** Capture is for local, real-time analysis only:
- audio buffers are reduced to numeric features in memory and then discarded;
- nothing is recorded, stored, exported or transmitted;
- there is no feature that combines captured audio with the visuals into a file;
- the capture layer will support choosing or excluding source applications.

**Decisions before 3.2:** (1) was decided on 2026-12-11: Core Audio process tap (TD-019). (2) is still open.
1. **Capture API.** The spec names ScreenCaptureKit (macOS 13+ audio). The alternative is a Core Audio process tap (`AudioHardwareCreateProcessTap`, macOS 14.2+): audio-only, under the narrower "system audio recording" permission instead of Screen Recording. See TD-018 once decided.
2. **Code signing.** The Mac has no code-signing identity (`security find-identity` shows 0). With ad-hoc signing the capture permission resets on every build (TD-007). The options are an Apple Development certificate (free Apple ID, added in Xcode) or re-granting after each build.

## 2026-12-11: Milestone 3.1, audio analysis core (TD-018)

### What was done
- New `AURALIS/Audio/` module (source-independent; no capture yet):
  - `FFTProcessor`: Hann-windowed vDSP real FFT with a calibrated one-sided power spectrum.
  - `AudioAnalyzer`: accepts interleaved, planar or mono chunks of any size and down-mixes them; 4096-sample window, 1024-sample hop. Per frame it produces:
    - six band levels (dBFS and 0…1);
    - RMS and loudness, and peak;
    - spectral centroid and brightness, spectral flux and onset strength;
    - energy variation and dynamic range.
    Non-finite samples are zeroed; buffers are preallocated; the spectral loops are vectorised.
  - `AudioSmoothing`: `ExponentialSmoother`, `EnvelopeFollower`, `ResponseCurve`, `TransientDetector`, and a default per-feature smoothing set.
  - `AudioFeatures` and `FrequencyBands`: the feature frame.
- Development-log plan for Phase 3, including the permitted-use rules and the two open decisions (above).

### Problems found and fixed
1. **A 40 Hz test tone leaked into the bass band** at −10 dB relative to its own band. This is the window's resolution, not a bug: 40 Hz is 1.7 bins from the 60 Hz edge. The test now uses a bin-centred 35.16 Hz tone, and the limit is documented (TD-018).
2. **A false onset at 0.04 s** at the start of a stream: one frame of flux history made noise look like an onset. Onsets are now reported only after 12 frames (0.25 s).
3. **The Debug build was slow** (7 s for 60 s of audio) because of per-sample closure calls. Mono ingestion now copies runs up to the hop boundary, and the centroid, flux and magnitude loops use vDSP. Debug: 4.2 s per minute of audio; Release: 0.58 s per 10 minutes.
4. **Two test runs hung for hours** after the Mac slept; the test host never exited. I stopped the runs I had started. Later runs exited normally.

### Tests: 79 of 79 pass (24 new)
- **FFT:**
  - the peak lands at the sine's frequency;
  - power is calibrated to the mean square at three amplitudes;
  - silence is zero;
  - bad sizes are rejected.
- **Analyzer:**
  - one frame per hop for any chunk size, and identical results for any chunking;
  - silence;
  - RMS, peak and loudness of a sine;
  - each band hears its own range, with the others more than 20 dB below;
  - the centroid follows pitch, and noise is the brightest;
  - a steady tone has no flux, while a new tone gives flux and an onset;
  - clicks give onsets and the gaps between them don't;
  - energy variation and dynamic range separate steady from pulsing sound;
  - the stereo down-mix matches mono;
  - non-finite samples are ignored;
  - the cost bound holds.
- **Smoothing:**
  - the 63% time constant;
  - update-rate independence;
  - attack versus release;
  - the response curve maps, clamps, shapes, is monotonic and handles NaN;
  - transients respect the refractory time and decay;
  - rapid onsets cannot pin the pulse;
  - smoothed features are at least 2× calmer than raw;
  - silence holds the brightness.

### Measurements
- Release: 20.8 µs per frame; 10 minutes of stereo audio in 10 ms chunks analysed in 0.58 s (1 028× real time, about 0.1% of one core).

### Not done yet
- No audio source is connected; nothing is shown in the app. That is 3.2 and 3.3.

## 2026-12-11: Milestone 3.2, system audio capture (TD-019)

### What was done
- **Decision:** a Core Audio process tap instead of ScreenCaptureKit (owner's choice, TD-019).
- **New files** in `AURALIS/Audio/`:
  - `AudioSource`: the boundary between capture and analysis, with typed errors.
  - `SystemAudioTap`: a global stereo tap excluding AURALIS, wrapped in a private aggregate device, with an IO block and format validation.
  - `CoreAudioProperties`: typed property reads, the process list, and a playback check limited to user apps.
  - `AudioBufferReader`: feeds interleaved or planar buffer lists to the analyzer and detects digital silence.
  - `AudioCaptureController`: control and IO queues, the snapshot under a `Mutex`, denial heuristics, an onset counter, and restart on output-device change.
- **App changes:**
  - `AppState`: audio on/off (persisted, off by default), a 4 Hz snapshot poll and a 2 s feature log.
  - Menu: an **Audio Analysis** toggle, a status line, and **Open Privacy Settings…** when access may be denied.
- **Info.plist:** `Config/AURALIS-Info.plist` carries `NSAudioCaptureUsageDescription`.

### Problems found and fixed
1. **The usage description was missing from the built app.** Xcode's generated plist drops the key. Moved it to a merged partial plist.
2. **Deadlock risk:** the IO block was dispatched synchronously onto the same queue that later calls `AudioDeviceStop`. Delivery now has its own queue.
3. **False "permission denied" hint** with access granted: `com.apple.CoreSpeech` always reports running output. The hint now counts only regular apps and their helpers, and is disabled once any signal has arrived.
4. **The first hit after silence was never an onset** (analyzer bug, found live): a silent frame cleared the previous spectrum, so the next frame's flux was 0. Silence is now a zero spectrum.
5. **Dense hits raised their own onset threshold** (12 of 19 clicks at 4 per second). Switched to a median-based threshold (TD-018).
6. **The `CoreAudioProperties.value` generic** produced a raw-pointer warning. It now uses `withUnsafeMutableBytes` and requires `BitwiseCopyable`.

### Tests: 90 of 90 pass (11 new)
- **Controller, with a synthetic fake source:**
  - analyses off the main thread with correct level and band;
  - zeros while apps play give "likely denied", but zeros in a quiet system don't;
  - a signal proves access, so later silence isn't denial;
  - start failures are reported;
  - stop and restart release the source;
  - clicks are counted as onsets (4 per second ±10%);
  - only user apps and their helpers count as playing;
  - format validation;
  - four-character-code formatting.
- **Analyzer:** sound after digital silence is an onset.

### Live check (generated test signal via `afplay -v 0.15`)
- Tones at 100 Hz, 1 kHz and 6 kHz of amplitude 0.075 read peak 0.07–0.08 and −25.4 to −25.7 dBFS (expected −25.5).
- Each tone sits in its own band (bass, mid, high) at 0.77 with the other bands at 0; centroid 109, 1 088 and 6 531 Hz.
- The tap starts in 0.06 s once permission is given. Playback is not affected.
- Onsets live: each tone change counted once, and the 0.5 s click train counted 7–8 for 8 clicks. 16 s of silence beforehand gave no false denial hint.

### CPU
- **Debug app:** capture on adds about 16% of a core (about 7% with audio off, about 23% on).
- **Cause:** a profile put the time in unoptimized Swift loops on the IO queue.
- **The same IO path measured offline** (buffer list → reader → analyzer → smoothing, 512-frame stereo chunks):
  - unoptimized: 11.8% of a core, reduced to 7.0% by vectorizing the down-mix, ring copy, peak and silence check;
  - optimized (Release): about 0.2%.
- A live Release measurement waits for 3.4: every new build needs the permission granted again.
- The running app is the build from before the vectorizing change. That change is covered by the down-mix, chunking and non-finite-input tests, not re-checked live.

## 2026-12-11: Milestone 3.3, audio debug window

### What was done
- **`AudioFeatureHistory`:** a ring of the last 560 frames (12 s), raw and smoothed, with sequence numbers. The capture controller appends every analysis frame. `frames(after:)` returns only unseen frames, so traces contain every frame (~47 per second), independent of the redraw rate.
- **`AudioDebugModel`:** pulls new frames on each tick and keeps 10 s. Freeze keeps consuming frames, so unfreezing resumes at "now". A capture restart (sequence reset) clears the traces and refetches. It is deliberately not `@Observable` (see problem 3).
- **The window** (`AudioDebugView`, a SwiftUI `Window`):
  - **Header:** state, format, frame count, time since signal, Freeze.
  - **Six band meters:** smoothed bar, raw line, dBFS.
  - **10 s traces**, raw grey and smoothed accent: loudness (−72…0 dBFS), brightness with the centroid in Hz, flux with onset-strength bars and the transient pulse, energy variation (0…1), dynamic range (0…40 dB).
  - **Table:** raw and smoothed values of every feature.
  - **Off state:** a button to turn analysis on.
- **How it renders:**
  - Meters and traces are Core Animation shape layers in an AppKit view (`AudioShapesNSView`) with its own 30 Hz timer.
  - All text (header, labels, table) is SwiftUI on one 4 Hz `TimelineView`.
  - The geometry is computed in one place (`AudioTraceGeometry`). The live view hands it to shape layers; the offline render strokes it with Core Graphics.
  - Nothing runs while the window is closed.
- **Menu:** **Audio Debug…** (⌘D) opens the window and brings the app forward (it is a menu bar agent).
- **Launch behaviour:** the window is suppressed at launch, so macOS can't restore it on its own. `--args -openAudioDebug YES` presents it, for development.

### Problems found and fixed
1. **Traces lost the first frames after a capture restart:** the model cleared them but didn't refetch from sequence 0. Fixed and tested.
2. **Labels overlapped the lines** in the offline render. Traces now reserve a label strip. The energy-variation scale is now 0…1 and the dynamic-range scale 0…40 dB, since 0…2 and 0…60 left typical music as a flat line.
3. **Render loop at 110% CPU** (first live run): the model was `@Observable` and updated inside `body`, so each update scheduled another redraw immediately. SwiftUI also compared ~470-frame arrays field by field on every pass. The model is now unobserved, and frames travel in `TraceFrames`, which compares by version.
4. **The window was expensive even without the loop.** All Release CPU figures are with the test signal playing:

   | Version | Window open | Window closed |
   |---|---|---|
   | 30 Hz SwiftUI `TimelineView` + `Canvas` | 31% | 7.1% |
   | Core Graphics `draw(_:)` (automatic 16-bit float backing store) | 429% (four cores) | |
   | Core Graphics `draw(_:)`, 8-bit layer | 40% | |
   | Core Animation shape layers, text at 4 Hz (final) | 22–24% | |

   - SwiftUI version: profiling showed per-frame text resolution and view-graph work.
   - Core Graphics `draw(_:)` with the backing store AppKit chose: profiling showed `vCGCompositeConstMask_ARGB16F`, CPU compositing into a float buffer.
   - With an 8-bit layer: CPU rasterization of the whole Retina view every frame.
   - The final version: the remaining cost is Core Animation committing ~2,000 path points 30 times a second, plus the 4 Hz text.
   - It is acceptable for a debug window that runs only while open. If it ever matters, the next step is lowering the trace rate or the point count.
5. **The analyzer speed test failed under machine load** (Spotlight indexing at ~180% CPU). It now measures the test thread's CPU time instead of wall time.

### Tests: 99 of 99 pass (9 new)
- **History:** incremental reads in order; wrap-around keeps the newest; reset restarts sequences.
- **Model:** trims to 10 s; freeze holds and resumes at now, without bumping the version while frozen; restart clears and refetches.
- **Offline window render:** `ImageRenderer` with real analyzer output (tones, clicks, noise), and the off state.
- **Live shape layers:** rendered with `CALayer.render(in:)`; the meter bars sit at the bottom, so the layers aren't flipped.
- Setting `TEST_RUNNER_AURALIS_RENDER_DIR` writes both PNGs for inspection.

### Live check (Release, test signal)
- Window open: the menu toggle, capture, traces and values all update.
- The log matches the earlier 3.2 figures (−25.5 dBFS tones in the right bands; onsets at tone changes and clicks).
- **Not verified by me: how the live window looks on screen.** The screenshot tool can't reach a menu bar app run from the build folder. The live layers were checked by rendering them in a test.

## 2026-12-11: Milestone 3.4, audio verification

### What was done
- **Delivery metrics.** Sources now pass each chunk's capture time (`AudioChunkTiming`: Core Audio host time and sample time of its first sample). The controller derives `DeliveryStats`:
  - latency from capture to the start of analysis (smoothed over ~1 s, plus the worst in the last 5 s);
  - analysis time per chunk, and chunk size;
  - timeline gaps while audio is playing, with the samples lost;
  - "idle skips": discontinuities in digital silence, which lose no audio.
- They appear in the debug window header and in the 2 s log line.
- **Device-change restarts are coalesced.** Switching output can fire several notifications at once; capture now restarts once, 0.2 s after the last.

### Measurements (Release, M1 MacBook Air)
| Check | Result |
|---|---|
| Capture start after launch | 0.14–0.16 s after the renderer is ready (6.7 s on the first launch of a new build, while macOS checks the new signature) |
| Latency, capture → analysis | 32.9 ms steady, worst 33.3 ms; includes the 10.7 ms chunk (512 frames at 48 kHz) |
| Analysis time | 60–100 µs per chunk (~1% of the chunk's duration) |
| Lost audio while playing | 0 gaps, test signal and music |
| Idle skips | a few in the first seconds after start, in silence only |
| 30-minute soak (16 s test tone every 5 min) | CPU 0.9% mean, 3.3% max; memory 32 MB → 22–24 MB, no growth; 0 gaps; no errors |

- The soak ran with the renderer idle (its window covered), so the CPU figure is capture and analysis alone. The app with the renderer drawing was 7% before audio; together they will be measured when audio drives the visuals (Phase 4).

### Live checks (with the owner)
- **Output switching** (speakers → Multi-Output Device → speakers): capture restarted on each switch (about 0.5 s) and picked up the audio on the new device, with no gaps. Switching back fired two notifications at once and restarted twice; fixed by the coalescing above. **The fix itself is not verified live**; tests pass.
- **Permission:**
  - Revoking the permission did not affect running capture (music still captured at −12 dB). macOS checks it only when the tap starts.
  - Revoked, then capture restarted from the menu: the status became "permission may be denied" 3 s later, with Open Privacy Settings…
  - Granted again, then restarted: audio came back at once.
  - Recovery therefore needs a restart (the menu toggle, an output change, or relaunch). macOS's "Quit & Reopen" in System Settings does that, so the usual path works. The app does not poll the permission.
- **Stale build found:** when macOS reopened AURALIS after a permission change, Launch Services picked an old Debug build in `build/DerivedData` (from before audio), whose menu had no audio items. It was rebuilt. With several copies of the app on disk, relaunches by macOS may open any of them.

### Tests: 102 of 102 pass (3 new)
- Delivery stats report latency, chunk size and gaps (fake source skipping ahead every 50 chunks).
- Skips during silence count as idle skips, not loss.
- A continuous timeline reports no gaps.

## 2026-12-11: Milestone 4.1, BehaviorEngine (continuous adaptation)

### Design (TD-020)
- I compared three mapping approaches: a hard-coded function, a data-driven route table, and a full modulation graph. I chose the route table: configurable (Codable), one entry per spec hypothesis, and each route with its own speed.
- **`ParameterMapper.swift`:** `AudioSignal`, `VisualTarget` (with clamp ranges), `MappingRoute`, and `MappingConfiguration.standard`, the spec's starting hypotheses limited to parameters the renderer already has:
  - sub-bass and bass → surface deformation (slow, 1.2–1.5 s attack, 3.5–4 s release);
  - loudness → exposure and bloom (moderate), and world evolution speed (very slow, 4 s / 8 s);
  - highs, high-mids and spectral flux → particle flow; highs → particle brightness (fast, 0.2–0.3 s);
  - spectral brightness → a touch of exposure.
- **`BehaviorEngine.swift`:** a pure value type that steps each route's envelope, scales the routes by a shared presence envelope (2 s in, 6 s out), sums and clamps per target, and produces `BehaviorOutput`.
- **Wiring:** `WorldSimulation` owns the engine and applies `base × (1 + offset)` before stepping world time. `AppState` supplies a feed returning smoothed features only while capture runs. Behaviour values join the 2 s audio log line ("Behavior: presence … speed … deform …").

### Problems found and fixed
1. **Capture never recovered from a start that failed while the permission prompt was open.** On a fresh build, `AudioDeviceStart` waited for the user, then failed with a Mach receive timeout (`0x10004003`). The user's Allow came after that, and the app stayed failed. The controller now retries a failed start after 2, 5, 15 and then every 30 s. An explicit start or stop cancels the pending retry and resets the backoff. Seen live: the attempt failed at 17:01:18, the retry 2 s later started capture.
2. **Audio controller tests timed out under load.** The new GPU render test runs alongside them and compiles shaders. That starved the fake source's 2 ms timer for seconds (load average above 30). The polling ceiling is now 30 s instead of 5 s; passing tests are no slower. The retry-cancellation test compares attempt counts before and after stop instead of assuming exactly one.

### Tests: 118 of 118 pass (16 new), three runs in a row
- **Engine:**
  - no audio leaves the world untouched;
  - music raises every target within its range;
  - geometry responds slower than particles, evolution speed slowest;
  - the world eases back after music stops (still more than half after 1 s, none after 40 s);
  - no per-frame jump above 0.02 when music starts and stops abruptly;
  - clamping; sensitivity scaling; determinism; frame-rate independence; JSON round trip.
- **Wiring:**
  - music bends the simulation's values and quickens world time;
  - without audio the world keeps evolving exactly as before;
  - a second display rendering the same instant does not double-step the engine.
- **Render:** the same moment rendered calm and with settled music. The musical frame is visibly different and brighter (more glow, deeper surface relief, busier particles); with `TEST_RUNNER_AURALIS_RENDER_DIR` both are written as PNGs.
- **Capture:** a failed start is retried until it works; stopping cancels a pending retry.

### Live check (Release, the owner's music, desktop visible)
- **Music at −13 dB, heavy bass (bands 0.77–0.98):** presence reached 0.82 after ~3 s and 1.0 after ~10 s. Settled offsets: speed +0.23, deformation +0.75 (range limit 0.8), particle flow +0.84…+1.02, particle brightness +0.25, exposure +0.14, bloom +0.31.
- **After the music stopped:** particles back to 0 in ~4 s, deformation +0.23 at 4 s and +0.01 at 12 s, presence 0.17 at 12 s.
- **The owner watched it and confirmed** the world became busier and brighter with deeper deformation while music played, and calmed down gradually afterwards.
- **The engine freezes while the desktop is covered** (rendering idle), by design. It resumes from where it was.
- **Frame rate unchanged:** 30 FPS, GPU 6.6–7.6 ms.

### Known issues and follow-ups
- **Loud, bass-heavy music almost saturates deformation** (0.75 of 0.8). Without adaptive normalization, quiet and loud tracks differ a lot. Tuning is milestone 4.4.
- **Sustained music gives a nearly constant offset.** That is by design for layer A; the musical events (layer B) come in 4.3.

## 2026-12-11: Milestone 4.2, structure, surface, colour and camera responses

### What was done
Six new `VisualTarget`s with routes in `MappingConfiguration.standard`, following the spec's hypotheses (§4.3) and Layer A list (§4.4):

| Target | Driven by | How | Speed (attack / release) |
|---|---|---|---|
| Structure warp (large-scale deformation) | sub-bass | amplitude of the organism's domain warp, new uniform `warpAmount` (0.55 nominal, at most +40%) | 2.5 s / 6 s |
| Expansion | bass | every structure's scale, at most +8% | 1 s / 3 s |
| Surface motion | mids, low-mids | rate of a new surface clock driving the fine detail drift (uniform `surfaceTime`), at most 3× | 0.5–0.6 s / 2 s |
| Colour temperature | brightness (cooler), bass (warmer) | luminance-preserving white balance of lights, sky, haze, halo and particles; surfaces untouched | 2 s / 5 s |
| Camera motion | energy variation, loudness | rate of a new camera clock the drift rig follows, at most +60% | 3–4 s / 8 s |
| Camera float | loudness, energy variation | a small offset of the camera position (three sines, 3.7–6.1 s), aimed at the same target | 3 s / 6 s |

- Sub-bass and bass now share deformation with the new targets: their deformation amounts went from 0.45/0.3 to 0.25/0.25, which also eases the near-saturation seen in 4.1.
- Speeds go through integrated clocks, never through scaled time, so a speed change cannot jump (TD-020).
- The `FrameUniforms` size is unchanged (the two new floats fill padding); the layout test was updated.

### Problems found and fixed
1. **Faster camera drift was not perceptible.** Live, the camera clock ran about 1.5× faster with music, but the owner saw no difference: the drift is too slow for a speed change to be noticed. I added the camera float (TD-020); the owner found it "noticeable and about right".
2. **The analyzer benchmark failed again under load** (6.49 s CPU against a 6 s limit, Debug build). Under contention the thread can run on an M1 efficiency core, 2–3× slower per CPU second. Release does the same work in ~0.45 s. The limit is now 15 s, still 4× faster than real time in the worst case.
3. **My first per-frame bound for the camera float was tighter than the design** (3 mm per frame against a peak of ~4.5 mm). The bound now matches the intended peak speed, which is about the autonomous drift's (under 0.3 units/s).

### Tests: 122 of 122 pass (6 new), twice in a row
- Every target moves with music (colour temperature may go either way) and stays in range. Large-scale warp responds slower than surface deformation, which is slower than particles.
- Continuity: no per-frame change above 2% of a target's range when music starts and stops abruptly.
- Without audio:
  - warp, scale, temperature and float are neutral;
  - the surface and camera clocks equal world time exactly;
  - structures equal the generator's and the camera equals the rig's.
- With music:
  - the surface clock runs more than 1.3× faster and the camera clock more than 1.05× faster;
  - forms grow by at most 8% and keep their centres;
  - the float is on.
- Colour temperature keeps luminance, cools or warms as signed, and leaves surface colours alone.
- Camera float: off at zero amplitude, peak near 0.13 units, at most 5 mm per frame.
- Renders:
  - calm against music (larger, more twisted, different surface);
  - every target at its upper limit, which still renders cleanly (no holes, no blowout).

### Live check (Release, the owner's music, desktop visible)
- **Settled values while music played** (bass-heavy, −13 to −17 dB): warp +0.23…+0.28, expansion +0.055…+0.060, surface +1.6…+1.7, temperature −0.04…−0.34 (warmer in bass-heavy passages, near neutral when brighter), camera clock +0.22…+0.39. With music the camera float sat at amplitude ~0.6–0.8; it was added to the log line after this check.
- **After the music stopped,** everything was back to neutral in ~15 s.
- **The owner confirmed** every described effect, and that the camera float is noticeable and about right.
- **Frame rate unchanged:** 30 FPS, GPU 6.4–8.5 ms.

### Known issues
- Saturation and differences between quiet and loud tracks are still untreated: that is tuning (4.4).

## 2026-12-11 — Milestone 4.3: expressive reactions, tried and removed

Built layer B (spec §4.4): short reactions (light pulse, swell of the forms, particle scatter) on significant musical moments, fed every analyzer frame so no onset falls between render frames.

### Iterations, each tried live with the owner's music
1. **Novelty events** (onset + loudness rise + flux excess, adaptive threshold, refractory time, per-minute budget): "not that often, sometimes random, too subtle".
2. **Novelty relative to the song's typical onset, stronger gains:** still felt random. The owner asked for reactions at the start of a bar, with the kick.
3. **Kick, tempo and bar tracker** (low-band rise, autocorrelation tempo, phase-locked beat grid, downbeat learned from accents): pulse on each downbeat kick. Locked live at 154 BPM. "Too late to the kick".
4. **Predicted downbeats**, pulse started 0.12 s ahead to cover analysis, feed, render and display delay: "on the kick now", but too often.
5. **Every fourth bar**, with big moments still accenting the next downbeat.

### Outcome
The owner decided against the feature: "i do not like this feature remove it". All 4.3 changes were reverted to the 4.2 commit and saved in git stash `4.3 expressive reactions`. Tests: 122 of 122 pass after the revert; Release and Debug build. This is a deliberate departure from spec §4.4, recorded in TD-020.

## 2026-12-11 — Milestone 4.4: tuning the continuous response

### Done
- **Adaptive normalization:** `SignalNormalizer` per audio signal; routes blend the signal's position in its recent range with its absolute level (`adaptation` 0.7, `adaptationTime` 10 s).
- **Soft limits:** `softClamp` replaces the hard clamp on summed offsets.
- **Stronger response:** light, glow, deformation and particle route amounts ×1.8, their ranges widened (exposure to +0.45, bloom +1.1, deformation +1.3, particle flow +2.0, particle light +1.0).
- **Behaviour view** in the audio debug window: presence, signal levels in their recent range, every target's offset as a bar against its limits. Window minimum size now 1000 × 820.

### Tests: 127 of 127 pass (5 new)
Normalizer centring and spread floor; soft limit monotone, continuous and bounded; a loud master moving above the bass curves keeps a deformation swing (0.088 at the first setting) where absolute-only stays pinned (0.000); quiet tracks respond more than absolute-only but less than loud ones; a pause does not reset what was learned. Debug window render includes the behaviour panel; every target at its new limit still renders cleanly.

### Live check (Release, the owner's music)
First setting (50/50, 20 s): loud track deformation +0.41–0.46, quiet track +0.20; within a song almost no movement. The owner: "the difference is so subtle i dont feel it". After strengthening (70/30, 10 s, ±1.5 spreads, larger amounts): "About right".

### Known issues
- Part of the first live session ran with the desktop covered (renderer idle, behaviour frozen), as designed.
- The mapping is still not exposed in settings (Phase 5).

## 2026-12-12 — Milestone 5.1: settings, quality presets, faster and beat-level response, organism responses

### Done
- **Settings window** (menu → Settings…, ⌘,): quality preset, seven visual sliders, particles/glow/atmosphere toggles, audio on/off, audio sensitivity, reactivity, Restore Defaults. Persisted as `settings.v1` (tolerant decoding, clamped).
- **Quality presets** Low / Medium / High (resolution 0.3 / 0.375 / 0.5, 40 / 56 / 72 steps, 12k / 24k / 40k particles, bloom σ 3.5 / 4 / 4.5, all 30 FPS), switched live.
- **Menu:** Quality, Visual Intensity, Motion Intensity, Settings….
- **Faster response:** shape, light, colour and camera route attack/release times 2–3× shorter; presence attack 2 → 1 s.
- **Hit layer:** kick → deformation, expansion, exposure, bloom, camera push; snare → bloom, exposure, cooler colour. Kicks predicted from the beat grid while locked (BeatTracker restored from the 4.3 stash).
- **Reactivity** setting (0–200%).
- **Organism:** voice → stretch, inner light, growth; harmonic change → wrinkles, inner light, twist; tonality → wrinkles, twist; hi-hats → skin shiver; loudness relative to the passage → growth; kicks → inner light pulse; harmonic centre → inner light colour.

### Tests: 154 of 154 pass (27 new)
Presets (ordering, Medium = standard), settings round trip and tolerant loading, each control's effect, simulation speed/camera/sensitivity, active particle counts; every preset renders, extremes stay clean, systems off change the image, live quality switch. Kick detection (every 120 BPM kick within 0.12 s, no snare false positives), snares over a bass bed, no hits on steady sound; kick response shows on the arriving frame and settles within 0.5 s; reactivity scales hits and speed; hit signals not normalized; camera movement 0 stops the push. Chord changes (C ↔ F♯ major: change > 0.3 at the switch, < 0.1 steady, centres opposite), voice on a tone vs noise, hi-hat pulses, locked kicks shown 50–150 ms early with one pulse per kick, continuous bounded growth, inner colour, music driving each organism target, organism renders (extreme, squat, skin only).

### Live check (Release, the owner's music)
- Settings window, presets, sliders, toggles and persistence: "all works".
- First response: "I want more responsiveness" → faster routes, hit layer, reactivity.
- Hits by detection felt "slightly off time"; with kick prediction: "timing is good".
- First organism version "feels cheap": the owner pointed at the skin effects (sine ripples and bands). Replaced by noise-based shiver and wrinkles: "its better now".
- GPU time on Medium with music ~9.5–10 ms per frame (was 6–10 ms), 29.5 FPS.

### Known issues
- No separate material or lighting quality in the presets yet; a quality change respawns the particles; the Glow toggle does not remove the sky halo.
- "Voice" cannot tell a singer from a lead synth or guitar.
- Kick prediction needs a few seconds of steady kicks to lock; before that, and for irregular rhythms, hits come from detection and lag ~0.1 s. After a song stops the grid may show one more predicted kick.
- `beatLead` (0.11 s) is tuned for built-in speakers; Bluetooth output adds ~0.15–0.25 s of latency, which would make hits early. Not tested.

### Follow-up (5.1d): learned drum patterns
- **Problem (live):** "the reactions to the kicks and drums where the organism zooms in is slightly late". The new beat log line showed the tracker locked at 79 BPM (confidence 1.0) on the owner's song, but kicks predicted vs detected grew at about the same rate: half the kicks were syncopated, and no snares were predicted, so those hits were ~0.1 s late.
- **Fix:** `HitPattern` learns each drum's slots among the 16 sixteenths of a four-beat cycle and predicts the reliable ones `beatLead` early; no predictions in silence. Diagnostics: beat tempo, confidence, lock and predicted/detected kick and snare counts in `AudioFeatures` and the 2 s Audio log line.
- **Tests: 156 of 156 pass (2 new).** A 90 BPM groove with an off-beat kick and backbeat snares: after learning, >90% of kicks and of snares shown 40–160 ms early, one pulse per kick; a slot that stops hitting stops being predicted.
- **Live:** on a second song (165 BPM) 104 snares predicted vs ~50 detected (mostly before lock and during one brief loss of lock at a section change); kicks were rare in that passage. The owner: "On time now".
- **Known:** the first 10–15 s of a song, swung or triplet drums, and hits outside the pattern are still detected (~0.1 s late). The snare detector (mid + high-mid bands) also catches other mid-range onsets, which the pattern then learns.

## 2026-12-12 — Milestone 5.2: multiple displays (in progress) and a kick-only subtle zoom

### Done
- **Multiple displays:** `DesktopManager` rewritten for one window per enabled display, reconciled on display changes; per-display pause while covered; `MetalRenderer` per-view `ViewComposition` (framing eased per view), `WorldSimulation.state(for:)` / `camera(framing:aspect:)`; `EnvironmentState.cameraPunch` kept so each view's camera gets the push; `FrameRenderer` caches targets per size; `Displays`/`DisplayInfo` (CG display UUID); `AppSettings.disabledDisplays`; Settings → Displays and a **Displays** menu. FPS counted on the first view; the performance log line notes GPU time per display frame and the view count.
- **Kick-only, very subtle zoom (owner feedback):** kicks must show a dominant low-band rise and a sub-bass rise (snares and toms no longer trigger the zoom or teach the kick pattern); push, swell and bulge at 10% of 5.1, eased.

### Tests: 163 of 163 pass (7 new)
View framing starts on its layout and eases with a 4 s constant; views share world time, structures and lighting but get their own composition and camera, and a view composed like the main one gets the main camera; the push reaches every view; targets of two sizes are both kept; views are tracked and forgotten and still receive quality changes; disabled displays persist and default to none. Snares and a 180 Hz tom over a bed are not kicks; offset kicks still are.

### Live check
- Built-in display only: one window at the desktop level, 1440×900 pt, display identified by UUID, 30 FPS (High quality: 17 ms GPU). **Not yet checked with a second display.**
- Kick zoom: at 30% the owner asked for 10%; at 10%: "it feels right now".

### Known issues
- Multiple displays unverified on hardware (window placement, framing per screen, hot-plug, GPU cost with two displays).
- A kick on the same instant as a snare does not zoom.

## 2026-12-12 — App icon, menu bar mark, install into Applications

- Owner chose a "glowing organism" icon, a matching menu bar mark and an Applications + Spotlight shortcut.
- `Tools/make_icon.py` draws the icon procedurally: a lobed dome with smooth-noise relief (a first version used sine ripples, which looked like the skin the owner had called cheap, so they were replaced), bioluminescent rim, uneven inner glow, halo and motes, on the macOS rounded-square body; plus a template ring-and-core mark for the menu bar.
- `AURALIS/Assets.xcassets` added (AppIcon in all macOS sizes, MenuBarIcon as template); `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`; the menu bar item uses the mark instead of an SF Symbol.
- `Tools/install.sh` builds Release and installs `/Applications/AURALIS.app`. Installed and registered; Spotlight finds it; the bundled `AppIcon.icns` shows the new icon.
- Not yet seen by the owner in the menu bar (the running copy predates the icon).

## 2026-12-12 — Kick zoom removed

- At the owner's request the kick's camera push, swell and bulge routes were removed; the kick still flashes light and glow. Tests now check there is no push on any view and that the flash still scales with reactivity. 168 of 168 tests pass. Installed to /Applications and launched; owner: "it works now".

## 2026-12-12 — Milestone 5.3 complete: lifecycle and performance mode

### Done
- `PowerMonitor`, `PowerState`, `PerformanceMode` (AppSettings, Settings and the menu); Low preset while saving power.
- System sleep and wake in `DesktopManager` (render pause, window reconcile) and `AppState` (audio stop before sleep, restart after wake); occlusion re-read on Space changes.

### Tests: 168 of 168 pass (5 new in LifecycleTests: Automatic/Always/Off decisions, critical heat override, reason priority, settings round trip, power source read).

### Live check
- On battery with Low Power Mode: started in power saving, 864×540 px, GPU 7 ms per frame, 30 FPS (17 ms at High).
- The owner checked Spaces, Mission Control, full-screen apps, sleep and wake (with music) and plugging/unplugging power: "all worked". The system log shows a sleep and wake at 17:30 with AURALIS running and no AURALIS errors after it.

### Known issues
- AURALIS's detailed info-level log lines expire within hours, so lifecycle events can't be reviewed later from the log; only errors persist.
- Right after the first launch from /Applications, audio capture failed three times (15:40–15:46, "start aggregate device failed") before working; most likely while the new copy's System Audio Recording permission was pending. Not seen since.

