# Architecture

## Layers

```
 UI (SwiftUI)          MenuBarContent ──reads/calls──► AppState
                                                          │ owns
 Desktop (AppKit)                                   DesktopManager ── DesktopWindow
                                                          │ hosts view of
 Rendering (Metal)     MetalRenderer (MTKViewDelegate) ── AuralisMetalView ── FrameRenderer
                          │ steps            │ encodes
 Engine                WorldSimulation    ScenePass · ParticleSystem · PostProcessPass ── RenderContext
                          │ uses WorldGenerator, LightingCycle
                          │ produces          ▲
                       EnvironmentState ──────┘
 GPU                   Organic · Atmosphere · Particles · Post · Fullscreen .metal (+ Organism.h, Atmosphere.h, Noise.h, Common.h, ShaderTypes.h)
```

Rules:
- **SwiftUI never touches Metal.** The UI only reads `AppState` and calls its methods.
- **The renderer knows nothing about windows or displays.** `FrameRenderer` takes a state and an output texture, and the tests use it to render offscreen.
- **The engine knows nothing about rendering.** `WorldSimulation` produces an `EnvironmentState`, which is a plain value type.
- **`ShaderTypes.h` is the single definition of the CPU/GPU structs.** It is imported into Swift through the bridging header and included by the Metal shaders.

## Per-frame flow (30 FPS)

1. `MTKView`'s display link calls `MetalRenderer.draw(in:)` on the main thread.
2. `WorldSimulation.advance(to:)` first asks its audio feed for the latest smoothed `AudioFeatures` and steps the `BehaviorEngine` by the wall-clock time since the last frame (Phase 4, TD-020); the resulting offsets bend the world's own visual values, including how fast world time runs. It then turns the time since the last frame into world time and a time step. Gaps longer than 1/15 s are clamped. It also eases the framing toward the current `CompositionLayout` (TD-016) and updates the camera, which aims the anchor at that framing point; then it asks `WorldGenerator` which structures exist at that time (a pure function of seed and time, TD-013), and asks `LightingCycle` for the palette and key light (also a pure function, TD-014).
3. `FrameRenderer.encodeFrame` builds `FrameUniforms` (448 bytes since 5.1, including the 224-byte `SceneLighting` rig with fog parameters and 3 shadow casters) and the structure array (8 × 192 bytes: structures sorted near to far, lobe positions precomputed, and each with a `SurfaceMaterial` resolved by `Materials` from its family, tint and the palette), both sent with `setBytes`, and encodes:
   - `ParticleSystem.encodeSimulation`: compute; initialises particles on the first frame, then updates them. The buffer is GPU-only.
   - `ScenePass`: two full-screen draws in one render pass:
     - The ray-march of every structure whose bounding sphere the ray crosses, stopping at the nearest surface. It writes HDR colour (`rgba16Float`; misses black, halo amount in alpha) and depth (`r32Float`, distance along the ray).
     - The atmosphere draw (`Atmosphere.metal`). It reads both with framebuffer fetch and writes the sky, the noise-shaped fog volume, key-light scattering with shafts, and halos (TD-015).
   - `ParticleSystem.encodeDraw`: point sprites added onto the HDR target, faded by comparing their depth with the scene depth.
   - `PostProcessPass`: bright-pass at quarter resolution, `MPSImageGaussianBlur`, then the composite (exposure, calm zones, vignette, ACES tone mapping, dithering) into the drawable.
4. The command buffer's completion handler records GPU time into `PerformanceMonitor`.

The intermediate targets (`SceneTargets`) are created once per drawable size. No GPU resources are allocated per frame; the CPU builds a few small arrays (at most 8 structures) per frame.
The organism's distance function lives in `Shaders/Organism.h`, so the ray-marcher and the particle simulation use the same surface. Every structure is the same organism evaluated in its own local frame (position, scale, seed, clock phase, presence). It has a fast mode (baked noise textures from `NoiseFields`, baked on the first frame) and a precise mode (analytic noise) used only for shading normals (TD-012).

## When rendering runs

`DesktopManager` pauses the `MTKView` unless all of these are true: the environment is enabled, the user hasn't paused it, the displays are awake, and the window is at least partly visible. When rendering resumes it calls `resetClock()`, so time spent paused doesn't count as world time.

## Where future phases plug in

- **Phase 2:** more fields in `EnvironmentState` for geometry, particles, lighting and atmosphere; more passes in `FrameRenderer`.
- **Phase 3:** an `Audio/` module running off the main thread and publishing `AudioFeatures`.
  - 3.1, done: `FFTProcessor` (windowed vDSP FFT, calibrated power spectrum) → `AudioAnalyzer` (any chunk size, mono down-mix, 4096-sample window, 1024-sample hop → one `AudioFeatures` frame every ~21 ms at 48 kHz) → `AudioSmoothing` (envelopes, smoothers, transient pulses).
  - All three are source-independent and single-threaded (owned by the capture queue).
  - 3.2, done: `AudioSource` (protocol) ← `SystemAudioTap` (Core Audio process tap + private aggregate device, TD-019). `AudioCaptureController` owns a control queue (start/stop/device changes) and an IO queue (delivery → `AudioBufferReader` → analyzer → smoothing), and publishes a `Snapshot` under a `Mutex`.
  - `AppState` owns the controller, persists the on/off choice, and polls the snapshot at 4 Hz for the menu and a 2 s log line.
  - 3.3, done: the controller also keeps the last 12 s of frames (raw and smoothed) in an `AudioFeatureHistory` ring with sequence numbers. `AudioDebugModel` pulls only unseen frames on each redraw.
  - `AudioDebugView` (a SwiftUI `Window` opened from the menu) is independent of the Metal renderer and runs only while open.
    - Meters and traces: `AudioShapesNSView`, Core Animation shape layers fed by `AudioTraceGeometry` on a 30 Hz timer.
    - Text: SwiftUI, refreshed at 4 Hz.
  - 3.4, done: sources pass each chunk's capture time (`AudioChunkTiming`: host time and sample time of its first sample). The controller turns it into `DeliveryStats` in the snapshot: latency (capture → analysis), processing time, chunk size, timeline gaps while audio plays (lost audio), and idle skips in silence (not loss). The debug header and the 2 s log line show them. Bursts of device-change notifications are merged into one restart, 0.2 s after the last.
  - `AudioDebugContent` composes the same pieces from plain data (shapes via Core Graphics), so tests render it offline.
- **Phase 4:** a `BehaviorEngine` between `AudioFeatures` and `EnvironmentState` (TD-020).
  - 4.1, done: `ParameterMapper.swift` holds the mapping as data: `AudioSignal` (bands, loudness, brightness, flux, energy variation) → `VisualTarget` (evolution speed, deformation, particle flow, particle brightness, exposure, bloom) through `MappingRoute`s (response curve, amount, attack, release), collected in a Codable `MappingConfiguration` with a global sensitivity. `BehaviorEngine` (a pure value type) runs each route's envelope, scales everything by a presence envelope (music playing → 1, silence → 0) and clamps each target's summed offset. `WorldSimulation` owns the engine and applies `final = base × (1 + offset)` to the values it chose itself.
  - `AppState` gives the simulation a feed that returns the capture snapshot's smoothed features only while capture is running, nil otherwise. The engine steps only when the world does, so it freezes with rendering (covered desktop, pause) and resumes without a jump.
  - The capture controller retries a failed start (2, 5, 15, then every 30 s) until it works or is stopped.
  - 4.2, done: six more targets. Structure warp (`FrameUniforms.warpAmount`, the organism's large domain warp), expansion (`EnvironmentState.structureScale`, applied to every structure's scale), surface motion and camera motion (rates of two integrated clocks, `surfaceTime` and `cameraTime`, which equal world time without audio), colour temperature (`ColorTemperature`: luminance-preserving white balance on the palette's lights and atmosphere, not on surface colours) and camera float (`CameraFloat`: a small three-sine offset of the camera position on the camera clock; the camera keeps its target). `BehaviorOutput.apply` writes all of them into the state after the generators ran, so nothing compounds across frames. `FrameUniforms` gained `surfaceTime` and `warpAmount` in existing padding (still 416 bytes).
  - 4.3, removed: expressive reactions (layer B) were built and tried live, then removed at the owner's request; the behaviour is the continuous layer only (TD-020).
  - 4.4, done: `SignalNormalizer` per `AudioSignal` (exponential mean and spread over `adaptationTime` = 10 s, fed only while music plays, spread floored by `AudioSignal.minimumSpread`) gives each signal's position in its recent range; each route's input is `absolute + (relative^gamma − absolute) × adaptation` (0.7). Summed offsets go through `softClamp` (identity to 70% of each bound, then tanh) instead of a hard clamp. Light, glow, deformation and particle routes and ranges were widened. `BehaviorOutput.signalLevels` and `AppState.behaviorOutput` feed the debug window's `BehaviorDebugView`.
- **Phase 5:** desktop application integration.
  - 5.1, done (TD-021, TD-022):
    - `AppSettings` (quality preset + `VisualSettings`) is loaded from and saved to UserDefaults by `AppState.updateSettings`, which also swaps the renderer's quality (`MetalRenderer.setQuality`) and hands the visual settings to `WorldSimulation`. `SettingsView` is a SwiftUI `Window`; the menu has Quality, Visual Intensity and Motion Intensity.
    - `VisualSettings.apply` runs after `BehaviorOutput.apply`; movement speed and camera movement scale the integrated clocks, and camera movement also scales the music's camera float and push.
    - Audio: `AudioAnalyzer` adds voice-range tonality, the harmonic centre (`tonalVector`) and harmonic change. `AudioSmoothing` adds `BandPulse` hit detectors (kick, snare, hat) and runs `BeatTracker`; while it is locked, `HitPattern` (one per drum) learns which sixteenth-note slots of a four-beat cycle hold kicks and snares and fires reliable slots `beatLead` early; detected hits in fired slots are consumed.
    - Engine: event signals (kick, snare, hat) bypass adaptation and reactivity time scaling; `BehaviorEngine.setReactivity`. New targets: camera punch (`CameraPunch`) and the organism's twist, stretch, ripple (skin shiver), ridges (wrinkles), growth and inner light, written to `EnvironmentState.organism`; the inner light's colour comes from the smoothed harmonic centre (`BehaviorOutput.innerColor`).
    - Rendering: `FrameUniforms.organismShape` / `organismLight` (+32 bytes); `Organism.h` applies stretch, twist, shiver and wrinkles; `Organic.metal` adds the inner light; `FrameRenderer.grown` moves lobes outward within the bounding sphere.
  - 5.2, implemented (not yet seen on a second display): `DesktopManager` keeps one `DesktopWindow` + `AuralisMetalView` per enabled display (`Displays`/`DisplayInfo`, keyed by the Core Graphics display UUID), reconciled on `didChangeScreenParametersNotification`; each view pauses while its own window is covered. All views share one `MetalRenderer`, `FrameRenderer` and `WorldSimulation`: every display's draw advances the simulation by the time since any view last drew, then `MetalRenderer` renders that view's `ViewComposition` (its layout and its own eased framing) via `WorldSimulation.state(for:)`, which recomputes only the camera (with the music's float and push). `FrameRenderer` caches intermediate targets per output size (up to 4). FPS is counted on the first view; GPU time is per display frame. `AppSettings.disabledDisplays` holds the displays turned off.
  - 5.3: `PowerMonitor` (App) reads battery (IOKit power-source type, polled every 5 s), Low Power Mode and thermal state (notifications); `PerformanceMode.isSaving` decides, and `AppState.effectiveQuality` swaps the renderer to the Low preset while saving (the user's preset is kept in settings). System sleep: `DesktopManager` stops rendering on `willSleep` and reconciles windows on `didWake`; `AppState` stops audio capture before sleep and restarts it 2 s after wake. Space changes re-read every window's occlusion.

## Composition (milestone 2.6, TD-016)
- `DesktopLayoutReader` (Desktop) measures the screen: menu bar and Dock from `frame`/`visibleFrame`, an estimated icon band from Finder's preferences, and the Stage Manager strip (best effort).
- It produces a `CompositionLayout` (Engine, pure value), which `DesktopManager` passes to `WorldSimulation.setComposition` on show and on screen changes. It is stored in `EnvironmentState.composition`.
- `WorldSimulation` eases `EnvironmentState.framing` toward the layout's subject position; `AutonomousCameraRig.camera(at:framing:aspect:)` aims the anchor there, and sets the lens (`verticalFieldOfView`), which opens slowly during wide passages (2.7).
- `PostProcessPass` uploads the zones as up to 4 rectangles in `PostUniforms`, and the composite quiets them.

