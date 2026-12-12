# Technical decisions

## TD-001 Project format: hand-written Xcode project with folder-synchronized groups
- **Options considered:** Swift Package Manager executable; XcodeGen or Tuist; an Xcode project.
- **Choice:** an Xcode project (format version 77) whose groups mirror the folders on disk, so new files under `AURALIS/` and `AURALISTests/` are picked up automatically.
- **Why:** a menu bar `.app` needs an Info.plist (`LSUIElement`), a compiled `default.metallib` and a hosted test bundle. SwiftPM doesn't reliably compile `.metal` files from the command line. XcodeGen and Tuist would be third-party dependencies, which the spec asks us to avoid.
- **Deviation from the spec's folder layout:** sources live under `AURALIS/` and tests under `AURALISTests/`, following the usual Xcode convention. The subfolders (App, Engine, Rendering, Desktop, UI) match the spec. No empty Audio files were created; they arrive in Phase 3.

## TD-002 Minimum macOS 15.0, built with the macOS 27.2 SDK
The spec targets macOS 15 or later. The development Mac runs 26.7.3 and Xcode 27.2. Any API newer than macOS 15 must be wrapped in `#available` checks, and the compiler setting `CLANG_WARN_UNGUARDED_AVAILABILITY` is on to catch misses.

## TD-003 Geometry technique for Phase 1: ray-marched SDF
- **Options considered:** a CPU or GPU mesh (marching cubes); a parametric mesh plus vertex displacement; a signed distance field (SDF) ray-marched in a fragment shader.
- **Choice:** an SDF built from a core plus four orbiting lobes merged with a smooth minimum (like metaballs), domain-warped by moving vector noise, with 2-octave fBm surface detail.
- **Why:** an SDF gives continuous deformation, merging and separation with no meshes to rebuild and no CPU work per frame. It's the most direct route to the spec's "flow, twist, merge, separate".
- **Trade-off:** cost scales with pixels × march steps, so render scale is the main quality setting (TD-006). Marching cubes stays an option for Phase 2 if we need many distinct objects.

## TD-004 Desktop integration: borderless window at `kCGDesktopWindowLevel`
- **Observed on macOS 26.7.3** (from `CGWindowListCopyWindowInfo`, front to back): Finder icons at level −2147483603, **AURALIS at −2147483623**, Dock wallpaper at −2147483624.
- **Window settings:** `.canJoinAllSpaces`, `.stationary`, `.ignoresCycle`, `.fullScreenNone`; `ignoresMouseEvents = true`; `canBecomeKey = false`.
- **Shown with `orderFrontRegardless()`,** because the app is a background menu bar agent that is never active.
- **Not yet tested:** Spaces switching, Mission Control, multiple displays, sleep/wake. These are Phase 5.
- **Rejected alternative:** replacing the wallpaper image. It can't show real-time content.

## TD-005 Rendering driver: MTKView on the main thread, uniforms via `setFragmentBytes`
`MTKView` provides display-synced timing, drawable management and pausing. The per-frame CPU work is trivial, so a separate render thread isn't worth the complexity yet. We'll revisit in Phase 2 if particle simulation needs CPU-side work.

## TD-006 Fixed render scale and frame cap (Phase 1)
The drawable is 0.375 × native pixels (1080×675 on this Mac) and the window server upscales it. The cap is 30 FPS and there are at most 56 march steps. These came from measurement: 0.5 scale cost about 13–17 ms of GPU per frame live; 0.375 costs about 9.5 ms, and the upscaled image looks practically identical (`DEVELOPMENT_LOG.md`).

## TD-007 Ad-hoc code signing and no sandbox (for now)
Local builds are signed ad hoc, which needs no Apple ID. **This is a known risk for Phase 3:** macOS ties screen and audio capture permission to the app's code signature, and ad-hoc signatures change every build, so the permission prompt would come back after each build. Before Phase 3 we should sign with a stable Apple Development certificate (a free Apple ID is enough).

## TD-008 Swift 6 language mode, Swift Testing
Strict concurrency is on from day one. UI, window and rendering classes are `@MainActor`. `PerformanceMonitor` uses `OSAllocatedUnfairLock` because GPU completion handlers run on other threads.

## TD-009 Multi-pass HDR pipeline with MPS blur
- **Options considered:** keep a single pass that tone-maps inside the ray-marcher; or a multi-pass HDR pipeline.
- **Choice:** the scene renders into `rgba16Float` plus a separate depth target; particles add light on top; bloom and tone mapping happen once at the end.
- **Why:** particles and future layers must add light before tone mapping, bloom needs HDR values, and particles need scene depth for soft occlusion.
- **Blur:** `MPSImageGaussianBlur` (Apple's optimized blur, part of the OS, so no dependency) at quarter resolution. Measured cost: background, bloom and composite together are about 0.9 ms.

## TD-010 GPU-resident particles with curl-noise flow
- **Options considered:** simulating particles on the CPU and uploading each frame; or a GPU compute simulation in a GPU-only buffer.
- **Choice:** GPU compute in a buffer the CPU never touches.
- **Why:** there's no per-frame CPU work or upload; measured at about 0.4 ms for 24,000 particles.
- **Motion:** the curl of a vector noise potential gives swirling flow without clumping into points or leaving holes. The organism's own distance function provides the push away from and swirl around its surface. Velocity relaxes toward the desired flow over about 0.7 s, so motion never snaps.
- **Drawing:** point sprites, which are hardware-supported and need no geometry buffer. Each is a soft round sprite, sized by depth while keeping its total light constant.

## TD-011 Ray-march step budget and the near-miss rule
A ray that runs out of steps while within 0.02 of the surface counts as a hit. Profiling showed the step limit isn't the cost driver: between 40 and 56 steps the time barely changed. Each distance evaluation is.

## TD-012 Baked noise textures for ray-marching, analytic noise for normals
- **Problem:** the noise-warped distance function, evaluated about 40 times per pixel, cost about 7.3 of 8.5 ms per frame.
- **Options considered:**
  - (a) Bake the noise into 3D textures.
  - (b) Ray-march at a lower rate and reproject between frames.
  - (c) Lower the render scale or frame rate.
- **Choice:** (a), used in a hybrid way.
  - Two tileable textures are baked once at startup: a 64³ warp field and a 128³ detail field, each 8 texels per noise cell.
  - The ray-march loop, occlusion and particles sample the textures.
  - Shading normals evaluate the same periodic noise analytically.
- **Why the hybrid:** textures everywhere were 3× faster but showed faceting in the lighting. Hardware trilinear filtering is piecewise-linear with limited weight precision, and normals are derivatives of the distance function. Ray-marching only needs the distance value, where the interpolation error (about 0.006 world units) is invisible.
- **Result:** 2.3× faster offscreen (8.5 → 3.6 ms) and about 1.9× faster live (13.5 → 7.0 ms), with no visible quality loss.
- **Constraint:** the texture sizes in `NoiseFields.swift` must match the periods in `Shaders/NoiseFields.h`. The second fBm octave uses a swizzle instead of a rotation, because a rotation would break tiling.

## TD-013 World composition: CPU-laid-out structures, each marched in its own bounds
- **Problem:** milestone 2.3 needs several structures at different depths without blowing the ~10 ms GPU budget.
- **Options considered:**
  - (a) One combined distance field (union of all structures), marched once.
  - (b) One bounding sphere per structure; each ray marches only the structures it crosses, nearest first, and stops at the first hit.
  - (c) Distant structures as pre-rendered impostors.
- **Choice:** (b). With (a), every step pays for every structure, even empty sky. (c) adds a pass and contradicts "no pre-rendered loops". With (b), a pixel only pays for the structures it actually crosses.
- **Layout (`WorldGenerator`):** stateless, a pure function of `(seed, time)`. 7 slots: the permanent anchor, 2 satellites, 2 middle forms and 2 distant forms.
  - Each non-anchor slot cycles: emerge (15%), fully formed, dissolve (15%), absent (10%).
  - A new placement is drawn only while the slot is absent, so nothing pops or jumps.
  - Layers are separated by distance so bounding spheres never overlap, and they stay clear of the camera orbit. Both rules are tested over long time spans and several seeds.
- **Emergence:** presence shifts the distance field (`kPresenceShift`), so a form condenses from its deepest point and dissolves back into it, rather than fading as a transparent ghost.
- **Two performance lessons, both measured against the previous build:**
  - A per-pixel sort of the structures (small dynamically indexed arrays) about doubled the scene cost even with one structure. The CPU now sorts structures near to far once per frame; the nearest-hit test keeps the result correct in any order.
  - Giving each structure its own clock phase stopped the compiler from computing the lobe orbits (16 sines) once per pixel; it then evaluated them at every step, doubling the cost again. Lobe positions are now computed on the CPU once per frame (`FrameRenderer.organismLobes`) and uploaded with each structure.
- **Constraint:** lobe spread is capped at 1. At 1 the lobes already reach about 2.99 local units, against a bounding radius of 3.

## TD-014 Materials and lighting: CPU-resolved material constants, one shading model
- **Problem:** milestone 2.4 needs a material per structure and a slowly changing palette, without shader branching or a visible change in the anchor's established look.
- **Options considered:**
  - (a) A material ID per structure and a `switch` in the shader. Simple, but divergent branches, and every new family means shader code.
  - (b) Material constants resolved on the CPU per frame (family × tint × palette), with one branch-free shading model on the GPU. The only branch is emission, which is uniform for a whole structure.
  - (c) Textures or lookup tables per material. Unnecessary for procedural surfaces, and more memory.
- **Chosen: (b).** Families differ only in numbers (wrap, transmission, iridescence, specular, sheen, edge glow, emission), so the palette can crossfade every material continuously, and new families need no shader change. `SurfaceMaterial` (96 bytes) travels with each structure; `SceneLighting` (160 bytes) sits inside `FrameUniforms`.
- **Palette:** five hand-tuned moods in linear light, crossfaded by `LightingCycle` as a pure function of seed and time, like TD-013. They stay dark in the background so the desktop stays calm; colour lives in sheen, rims, particles and emission.
- **Regression guard:** the pearl family under the first mood reproduces the Phase 2 constants exactly, and a test pins this.
- **Cost (measured back to back):** about +0.3–0.4 ms offscreen, from the extra shading terms. Structures are now passed to shader functions by `constant` reference instead of by value.

## TD-015 Atmosphere: a few-sample fog integral in a framebuffer-fetch pass
- **Problem:** milestone 2.5 needs a noise-shaped fog volume and light scattering (glow, shafts) within the remaining GPU budget, about 1 ms live.
- **Options considered:**
  - (a) A full volumetric ray-march, with dozens of samples and real shadow rays into the SDF per sample. Far too expensive.
  - (b) Screen-space radial-blur "god rays" in post. Cheap, but not a volume: no fog banks, and depth plays no part.
  - (c) A short jittered fog integral per pixel (≤ 8 samples): density from the baked noise texture, sky-coloured ambient light, key-light in-scattering with a Henyey–Greenstein phase, and analytic soft shadow columns behind a few nearby casters.
  - (d) Option (c) at half resolution with depth-aware upsampling. Cheaper, but more machinery, and edge artefacts at silhouettes.
- **Chosen: (c), with (d) kept in reserve.** Fog banks, glow and shafts all come from one model, and with sky-coloured ambient and uniform density it reproduces the previous distance fog exactly.
- **Where it runs:** a second full-screen draw in the scene render pass. It reads colour and depth through framebuffer fetch, which is available because the app is Apple silicon only (`ARCHS = arm64`), so there is no extra texture traffic. The ray-march leaves misses black and passes the halo amount in alpha.
- **What kept it cheap (all measured):**
  - Shadow casters fixed by slot (the anchor and the satellites) and passed in the uniforms. Looping over every structure at every sample cost ≈3.5 ms.
  - A per-pixel ray-versus-column cull.
  - A sample count proportional to the fog span: rays ending on the nearby anchor use 1–2 samples.
- **Result:** about +0.4 ms offscreen against 2.4. Live headroom against the 10 ms budget is now small; option (d) is the next step if 2.6 and 2.7 need room.

## TD-016 Composition: measured calm zones, an aimed camera and a post-process calm mask
- **Problem:** milestone 2.6. The environment sits behind desktop icons, the menu bar and the Dock. The subject should sit in the open area, and those zones should stay quiet so labels remain legible. The camera should feel composed, not just orbit.
- **Where the zones come from (options):**
  - (a) Exact icon positions through Accessibility (Finder's desktop elements). Needs a permission prompt; that belongs to Phase 5.
  - (b) Listing `~/Desktop`. Triggers a privacy (TCC) prompt and still gives no positions.
  - (c) Screen geometry plus Finder's preferences: menu bar and Dock exactly from `NSScreen.frame` minus `visibleFrame`; an estimated band of two icon columns on the right, sized from Finder's icon size and grid spacing; the Stage Manager strip from an undocumented `com.apple.WindowManager` key, best effort.
- **Chosen: (c)** for now; (a) stays the Phase 5 upgrade. The layout is a pure value type (`CompositionLayout`), built by `DesktopLayoutReader` and rebuilt on screen-parameter changes.
- **Framing:** the camera aims so the anchor projects onto the centre of the open area (clamped to ±0.35 NDC), plus a ±0.05 wander. The aim is solved directly from the projection, with two correction steps, so it is exact at any offset. The framing eases toward a new layout with a 4 s time constant, so a Dock change never jumps the view.
- **Camera paths:**
  - The azimuth rate swells and ebbs over about 12 minutes (0.0135–0.0765 rad/s), giving long lingering passages between slow sweeps.
  - A framing dolly backs the camera off (up to 0.5 units, with a soft knee) when the organism's lobes would extend beyond about 60% of the frame height. It uses the same lobe orbits as the renderer.
  - The orbit stays within 5.1–6.0 units, inside every middle-layer structure's bounds (≥ 6.15).
- **Calm treatment:** applied in the final composite after bloom and before tone mapping, so glow spilling into a zone is quieted too.
  - Inside a zone: a 30% desaturation, a highlight compressor (`c / (1 + 3c)`) and 12% dimming. The dark background barely changes, so the zones never read as boxes.
  - A 9%-of-width feather outside each zone; up to 4 rectangles in `PostUniforms`.
- **Rejected:** darkening the scene itself inside zones (costs the ray-march nothing but needs per-pixel zone tests in two shaders), and pushing structures away from zones in world space (fights the camera motion).
- **Cost:** about +0.1 ms offscreen for the calm mask. Reframing changes cost by ±0.5 ms depending on how much of the frame the forms cover.

## TD-017 Performance metric: saturated throughput, not live milliseconds
- **Problem:** the Phase 2 budget was "about 10 ms of GPU time per frame at 30 FPS", read from the live command-buffer timings. In 2.7 that metric proved unreliable as a measure of work:
  - live ms are work divided by a clock the GPU picks itself; at 30 FPS it runs well below full clock;
  - the same frame measured 5.6 ms back to back, 8.3 ms paced at 30 FPS;
  - removing 21% of the pixels left the paced figure unchanged within noise;
  - even "full clock" timings with a wait between frames drifted ±10–40%: a quarter of the pixels cost 70% of the time.
- **Chosen:** measure GPU work as throughput with three frames in flight (the GPU never idles, so it stays at full clock), alternating the baseline and the variant build to cancel outside load. Identical builds measure within 0.1% of each other; pixel count scales the result as expected.
- **Budget, restated:** keep saturated throughput at or below about 6 ms per frame at 1080×675 on the M1 (18% of a 30 FPS frame). The live figure remains a health check: 30.0 FPS and live GPU time below the frame interval.
- **Consequence:** small shader optimizations can only be judged this way; several that looked like gains or losses earlier were noise.

## TD-018 Audio analysis: 4096/1024 vDSP FFT, calibrated bands, relative flux
- **Window and hop:** 4096 samples (85 ms at 48 kHz) analysed every 1024 (21 ms).
  - 2048 samples would halve the latency, but its 23 Hz bins leave the 20–60 Hz sub-bass band with fewer than two bins; 4096 gives it three.
  - The world reacts on a scale of hundreds of milliseconds, so 85 ms of window is acceptable; onsets are still placed to within one 21 ms hop.
  - Band edges are soft: the Hann main lobe is ±2 bins (±23 Hz).
- **Calibration:** the one-sided power spectrum sums to the signal's mean square, so band levels and RMS share one dBFS scale (a full-scale sine reads −3 dB). Normalized values map −72…−12 dBFS to 0…1.
- **Flux:** the rectified magnitude increase divided by the frame's total magnitude. It measures change, not loudness, so quiet and loud music are judged alike.
- **Onset strength:** flux above its recent median plus twice the mean absolute deviation from it (1 s history), scaled by that deviation. It is reported only after 0.25 s of history. (Changed in 3.2: the original mean + 1.5 standard deviations let dense hits, 4 per second, raise their own threshold, and caught 12 of 19 clicks.)
- **Silence** is treated as a zero spectrum, so the first sound after a pause reads as full change. (Fixed in 3.2: before, the first frame after silence had flux 0, so the first hit after every pause was missed.)
- **Energy variation:** the coefficient of variation of RMS over 2 s. **Dynamic range:** 95th minus 10th percentile of short-term loudness over 3 s.
- **Smoothing:** attack/release envelopes and exponential smoothers, all `dt`-based (independent of the update rate), plus a transient detector with a refractory time and an exponential decay, so a stream of onsets cannot pin the pulse at 1. Per-visual-parameter response speeds belong to the BehaviorEngine (Phase 4); this layer only removes jitter.
- **Silence gate** at −60 dBFS: band and spectral features read zero and the centroid holds its last value.
- **Cost:** 20.8 µs per frame in Release, about 0.1% of one core at real time.

## TD-019 Audio capture: Core Audio process tap instead of ScreenCaptureKit
**Decision (owner, 2026-12-11):** capture system audio with a Core Audio process tap. This deviates from the spec, which named ScreenCaptureKit.

**Why:**
- ScreenCaptureKit delivers audio only as part of a screen-capture stream, under the Screen Recording permission. AURALIS needs sound, not pixels.
- A process tap is audio-only, under the narrower "System Audio Recording" permission (`kTCCServiceAudioCapture`, prompt text from `NSAudioCaptureUsageDescription`).
- It also supports per-process include/exclude. The cost is lower-level code: a private aggregate device and an IO block.

**How it works:**
- A private, unmuted, stereo global tap (`CATapDescription(stereoGlobalTapButExcludeProcesses:)`) excludes AURALIS and any user-excluded apps.
- The tap sits in a private aggregate device clocked by the default output device, with drift compensation on.
- An IO block delivers 32-bit float audio. The capture rebuilds itself when the default output device changes.
- It requires macOS 14.2; the deployment target is 15.0.

**Threading:**
- Audio arrives on a dedicated IO queue that owns the analyzer. Start, stop and restart run on a separate control queue.
- They must be separate: Core Audio dispatches IO blocks synchronously, and `AudioDeviceStop` waits for the IO cycle, so stopping from the delivery queue deadlocks.
- Readers copy a snapshot under a `Mutex`.

**Permission:**
- Analysis is off by default; the menu toggle starts it, and the first start shows the macOS prompt.
- While the prompt is open, tap setup blocks inside Core Audio (on the control queue, so the UI is unaffected).
- There is no public API to read the decision. While denied, the tap delivers exact zeros.
- The UI shows "permission may be denied" only when no non-zero sample has arrived since start and a regular app (or its helper process) is playing.
- Measured in 3.4: macOS checks the permission only when the tap starts. Revoking it does not stop a running capture, and granting it does not revive a denied one; it takes effect at the next start (toggling Audio Analysis, an output change, or relaunch). Changing it in System Settings offers "Quit & Reopen", which restarts the app and so applies it.
- System daemons are ignored, because `com.apple.CoreSpeech` permanently reports running output while silent. Once any signal has arrived, access is proven and the hint is off until capture restarts.

**Info.plist:**
- Xcode's generated Info.plist drops `INFOPLIST_KEY_NSAudioCaptureUsageDescription`.
- The key therefore lives in `Config/AURALIS-Info.plist`, which Xcode merges via `INFOPLIST_FILE`. It sits outside the synchronized `AURALIS/` folder, so it isn't copied as a resource.

**Permitted use:**
- Buffers are reduced to numbers in memory and discarded.
- Nothing is recorded, stored, exported or transmitted.
- No Spotify (or other service) API is used.

**Known limitation:** ad-hoc signing makes macOS ask again after every rebuild (TD-007). An Apple Development certificate would fix this.

## TD-020 Music-reactive behaviour: a data-driven route table with per-route envelopes

**Decision (2026-12-11, milestone 4.1):** the BehaviorEngine evaluates a list of routes, each mapping one audio signal to one visual parameter through a response curve, an amount and its own attack/release envelope. Influence is applied as a clamped relative offset on the value the autonomous simulation chose (`final = base × (1 + offset)`), and every route is scaled by one shared "presence" envelope.

**Alternatives compared:**
- **Hard-coded mapping function:** least code, but not configurable (spec §4.3 asks for configurable, extensible mappings), and every tuning change is a code change.
- **Route table (chosen):** each spec hypothesis ("sub-bass → large-scale deformation") is one data entry; routes to the same target add up; speeds per route give "different visual properties react at different speeds" (§4.2) directly. Codable, so settings or a tuning file can replace it without code changes.
- **Full modulation graph** (nodes, combinators, cross-modulation): most expressive, but far more machinery than six to a dozen routes need, and harder to reason about.

**Why relative offsets on the simulation's values:** audio must bend the world's existing behaviour, never replace it (§4.5). With no audio every offset is zero and the world is exactly the autonomous one; the clamp ranges (for example deformation −20…+80%, exposure −10…+25%) keep music from overpowering it.

**Why a presence envelope:** without it, the world would snap between "listening" and "idle" when music starts and stops. Presence rises over ~2 s when non-silent audio arrives and falls over ~6 s after it stops, so the world eases into and out of listening (environmental continuity, §5).

**Time:** the engine runs on wall-clock steps (capped at 0.25 s), not world time, because it modulates world time itself (evolution speed). It steps only when the simulation does, so it freezes while rendering is paused and resumes where it left off.

**Speed changes go through integrated clocks (4.2).** Targets that change how fast something moves (surface drift, camera drift) never scale a time value directly, which would make the motion jump when the factor changes. They set the rate of their own clock (`surfaceTime`, `cameraTime`), integrated every step; with no audio the clocks advance exactly with world time.

**Camera: speed alone was not enough (4.2, seen live).** A faster camera drift (up to +0.4 including world speed, about 1.5×) was measured but not perceived: the drift is so slow that there is no reference to compare it with. A gentle float of the camera position was added (at most 0.13 world units, about 1.5° of view, 3.7–6.1 s periods, amplitude fading in over 3 s). The owner found it noticeable and about right.

**Adaptive normalization (4.4).** Live, loud masters held the bass bands at 0.80–0.95, above every bass curve's top, so those routes sat at full and the world stopped following the song; quiet tracks barely reached the curves. Compared: (a) hand-tuned absolute curves (fails across tracks and volumes), (b) automatic gain on the audio before analysis (would also distort the debug window's measurements and the analyzer's silence gate), (c) per-signal normalization in the BehaviorEngine (chosen). Each signal's position within its own recent range (mean ± 1.5 spreads over ~10 s, learned only while music plays) is blended 70/30 with its absolute curve value, keeping both the track's overall level and its dynamics. A first setting (50/50, 20 s, ±2 spreads, original amounts) was measured live as too subtle within a song; the final one, with light, glow, deformation and particle responses ~1.8× stronger and wider limits, the owner found about right.

**Soft limits (4.4).** Offsets are eased into their range (linear to 70% of a bound, then tanh) instead of hard-clamped, so several routes adding up approach a limit smoothly instead of flattening against it.

**Expressive reactions (layer B) were built in 4.3 and then removed at the owner's request (2026-12-11).** Three versions were tried live: novelty events with an adaptive threshold (felt random, too subtle), pulses on every bar's downbeat kick from a kick/tempo/bar tracker, predicted 0.12 s ahead to cover the pipeline delay (on the kick, but too frequent), and the same pulses every fourth bar. The owner did not want the feature. This departs from spec §4.4 (layer B), by the owner's decision. The music response is the continuous layer only. The work is kept in git stash `4.3 expressive reactions` (BeatTracker, ExpressiveReactions, particle scatter uniform, tests) in case it is wanted later.

## TD-021 Settings and quality presets: user multipliers applied after the music, presets as RenderQuality values

**Decision (2026-12-12, milestone 5.1):** user controls are a `VisualSettings` value of multipliers (1 = as the world makes it) applied to the state after the simulation and the BehaviorEngine, and quality presets are three fixed `RenderQuality` values the renderer can swap live.

**Alternatives compared:**
- **Controls as extra routes or offsets in the BehaviorEngine:** one mechanism, but user choices would then be mixed with the music's soft limits and presence envelope, and "deformation 0" would not reliably mean no deformation.
- **Multipliers after the music (chosen):** simple to reason about (the user scales the final world), cannot fight the music's limits, and leaves the autonomous and music layers untouched. Speed controls go through the existing integrated clocks so they never cause a jump.
- **Free-form quality (separate sliders for scale, steps, particles):** more control, but invites combinations that miss the frame budget; three presets are what spec §8 asks for.

**Live quality switch:** `MetalRenderer.setQuality` builds the new `FrameRenderer` first and swaps it in only if that succeeds, so a failure keeps the old preset. The particle buffer is re-created, so particles respawn once.

**Settings storage:** one JSON blob in UserDefaults (`settings.v1`), decoded tolerantly (missing keys keep defaults, values are clamped), so settings from older or newer builds still load.

**All presets at 30 FPS.** Medium measures 6–10 ms of GPU time on the M1 Air, which would fit 60 FPS, but the timing problem 60 FPS would help (hits arriving late) was solved by prediction instead (TD-022), at no power cost.

## TD-022 Beat-level hits with predicted kicks, and organism responses to musical content

**Decision (2026-12-12, milestone 5.1):** a hit layer of event signals (kick, snare, hi-hat) drives short responses; kicks are shown at the beat tracker's predicted beat while it is locked; three spectral content estimates (voice-range tonality, harmonic centre, harmonic change) drive new organism parameters (twist, stretch, skin shiver, wrinkles, lobe growth, inner light).

**Hits.** `BandPulse` detects a band's level jumping above its own ~0.25 s baseline, in normalized decibels (so independent of loudness), follows the hit to its peak and decays in ~0.12 s; a held level or bass line does not keep it up. Kick: sub-bass + bass; snare: mid + high-mid; hi-hat: high. Event signals skip the adaptive normalization (it would turn the gaps between hits into a steady offset) and the reactivity time scaling.

**Timing: prediction rather than lower latency.** Live, detected hits felt slightly off. The delay from sound to screen is ~100–130 ms (33 ms measured capture latency, ~10–40 ms for the hit to show in the 85 ms analysis window, up to a 33 ms frame wait and the display pipeline). Compared: (a) shorter analysis windows or time-domain filters (saves ~20–30 ms at most), (b) 60 FPS (saves ~30 ms, costs power), (c) predicting kicks from the tempo (chosen: removes the whole delay on steady music, and it was what made 4.3's pulses feel on the kick). `BeatTracker` (from the removed 4.3 work) locks a beat grid to the kicks; while it is locked, kicks fire `beatLead` = 0.11 s before the predicted beat, and the detected kick near that beat is consumed silently. Off-grid kicks and unlocked music fall back to detection. This restores only the tracker, not 4.3's bar pulses.

**Learned drum patterns (5.1d).** Live, the zoom on kicks and drums still felt slightly late. Logging the tracker showed it locked (79 BPM, confidence 1.0) but only half the kicks fell on the beat; the syncopated half, and every snare, were detected and therefore late. Compared: (a) a larger lead for everything (would make on-beat hits early), (b) faster detection (cannot remove ~0.1 s), (c) learning the pattern (chosen). `HitPattern` keeps, per drum, a leaky probability (rate 0.3 per bar) for each of the 16 sixteenth-note slots of a four-beat cycle on the locked grid, learned from every detected hit (shown or consumed); slots at or above 0.55 are fired `beatLead` early, and detected hits in a fired slot are consumed. Kick slots on the beat start at 0.6, so the previous behaviour holds from the moment of lock; a slot that stops hitting drops below the threshold within about a bar. The cycle need not start on the downbeat. No prediction while the audio is silent. On the next song the log showed 104 snares predicted against about 50 detected (mostly before lock), and the owner found the hits on time.

**Reactivity setting.** 0…2: continuous routes' attack and release scale by 2^(1 − reactivity); hit routes scale by reactivity. 1 is the standard.

**Musical content (spectral estimates, not source separation).** Chroma from 110–2 000 Hz folded onto the circle of fifths gives a harmonic centre (its direction becomes the inner light's hue, so related chords get related colours; its length is clarity) and harmonic change (1 − cosine similarity of ~0.1 s and ~1.5 s chroma averages). Voice is the voice range's (250–3 500 Hz) share of the spectrum × tonality (1 − spectral flatness, with noise's ~0.56 flatness as zero) × level. A lead synth or guitar counts as voice; this is stated in the README.

**Organism parameters.** Additive targets, 0…1, applied in `Organism.h`: stretch (vertical, volume roughly kept) and twist distort the local frame, and the distance is scaled by the stretch so it stays conservative; the bounding sphere widens with the stretch. Growth moves lobes outward on the CPU, never past 2.45 units or past where a lobe already was (so it is continuous at zero). The inner light reuses the luminous material's vein field for every material.

**Skin, revised.** The first skin effects (sine ripples travelling up the body, sine bands around it) looked cheap to the owner: geometric patterns laid on the body. They were replaced by effects made of the body's own noise: a finer third octave of the detail noise (shiver, on hi-hats, settling over ~0.25 s) and ridged noise creases (wrinkles, on harmony). The owner found it better.

## TD-023 Multiple displays: one window per display, one shared world, per-display composition

**Decision (2026-12-12, milestone 5.2):** each enabled display gets its own desktop window and Metal view; all views share one simulation, one renderer and one GPU resource set; each view renders the shared moment with its own composition (aspect, calm zones, framing) and camera.

**Alternatives compared:**
- **One window spanning all displays:** a single view, but displays differ in scale factor, refresh rate and arrangement (gaps, offsets), a window cannot reliably span them at the desktop level, and the organism would be cut by the bezel.
- **Independent worlds per display:** simple, but different organisms on each screen, double simulation and audio work, and no sense of one environment.
- **Shared world, per-display view (chosen):** the same moment everywhere (spec: "all screens show the same moment of the same world"), each screen framed for its own layout. GPU cost grows with each display.

**Shared simulation, several display links.** Each view's display link calls `draw`; the simulation advances by the wall time since any view last drew, so total world time is right whatever the refresh rates. Each view's framing eases by its own elapsed world time. Particles are simulated in each draw with that partial step and drawn by every view.

**Display identity.** Displays are remembered by their Core Graphics UUID (stable across reconnects), stored as a set of disabled displays, so a newly connected display shows the environment by default.

**Not yet verified on a second display.** The window placement, per-display framing and hot-plugging need real hardware; only the built-in display was checked live.

## TD-024 Kick-only, very subtle zoom

**Decision (2026-12-12, 5.2 feedback):** the kick's camera push, swell and bulge are 10% of the 5.1 amounts (eased in over a frame, out over ~0.15 s), and a hit counts as a kick only if, on its frame, the low bands rise more than the mid bands and the sub-bass rises at least half as much as the bass band. The owner wanted the zoom "with the kick only" and "very subtle"; the sub-bass test excludes toms and snare bodies (which reach the 60–250 Hz band but not 20–60 Hz). Out of digital silence any attack leaks into every band, so the test assumes a music bed (as real music has). A kick on the same instant as a snare reads as a snare. The owner tried 30% ("make it 10%") and then found 10% right.

**Update (2026-12-12):** the owner then asked to remove the zoom entirely. The kick's camera-push, swell and bulge routes are gone; kicks only flash light and glow. The kick-only detection stays (it still decides which hits flash and what the kick pattern learns). The `.cameraPunch` target and `CameraPunch` plumbing remain, with no route, so the output is always 0.

## TD-025 Lifecycle: power-saving by quality preset, explicit sleep handling

**Decision (2026-12-12, milestone 5.3):** saving power means rendering with the Low preset (not a lower frame rate or a pause), chosen by a performance mode (Automatic / Always On / Off); system sleep stops rendering and audio capture explicitly and restarts them after wake.

**Alternatives compared (power):**
- **Lower frame rate (e.g. 20 FPS):** saves GPU time but makes motion visibly choppier, and the display link already runs at 30.
- **Pause on battery:** saves the most, but the app then does nothing on a laptop for much of the day.
- **Low preset (chosen):** reuses the tested quality path (render scale, ray steps, particles); measured 17 → 7 ms GPU per frame at 30 FPS. The user's preset stays stored and returns when power is back.

**Triggers.** Battery from IOKit's providing power source, polled every 5 s (avoids a C run-loop callback for a change where seconds don't matter); Low Power Mode and thermal state from `ProcessInfo` notifications. Priority for the reason shown: heat, then Low Power Mode, then battery. A critically hot Mac saves power even with the mode Off.

**Sleep.** The display link stops by itself when the displays sleep, but audio devices are rebuilt across system sleep, so capture is stopped before sleep and started 2 s after wake; windows are reconciled after wake because displays may have been connected or removed meanwhile. Spaces need no special handling beyond re-reading occlusion: the windows already join all Spaces and stay put in Mission Control.

