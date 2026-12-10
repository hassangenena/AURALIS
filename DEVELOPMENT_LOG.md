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
