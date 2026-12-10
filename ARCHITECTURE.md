# Architecture

## Layers

```
 UI (SwiftUI)          MenuBarContent ──reads/calls──► AppState
                                                          │ owns
 Desktop (AppKit)                                   DesktopManager ── DesktopWindow
                                                          │ hosts view of
 Rendering (Metal)     MetalRenderer (MTKViewDelegate) ── AuralisMetalView
                          │ steps            │ encodes
 Engine                WorldSimulation    OrganicPass ── RenderContext (device, queue, pipelines)
                          │ produces          ▲
                       EnvironmentState ──────┘
 GPU                   Organic.metal (+ Noise.h, ShaderTypes.h)
```

Rules:
- **SwiftUI never touches Metal.** The UI only reads `AppState` and calls its methods.
- **The renderer knows nothing about windows or displays.** `OrganicPass` takes a state, a target size and a render pass descriptor, and the tests use it to render offscreen.
- **The engine knows nothing about rendering.** `WorldSimulation` produces an `EnvironmentState`, which is a plain value type.
- **`ShaderTypes.h` is the single definition of the CPU/GPU structs.** It is imported into Swift through the bridging header and included by the Metal shaders.

## Per-frame flow (30 FPS)

1. `MTKView`'s display link calls `MetalRenderer.draw(in:)` on the main thread.
2. `WorldSimulation.advance(to:)` turns the time since the last frame into world time. Gaps longer than 1/15 s are clamped so the world never jumps forward. It also updates the camera.
3. `OrganicPass.makeUniforms` turns the `EnvironmentState` into `FrameUniforms` (about 96 bytes), which go to the GPU with `setFragmentBytes`. No buffers are allocated per frame.
4. A single full-screen triangle runs the ray-marching fragment shader.
5. The command buffer's completion handler records GPU time into `PerformanceMonitor`, which is lock-protected.

Main-thread CPU work per frame is a few microseconds of math. All visual cost is on the GPU.

## When rendering runs

`DesktopManager` pauses the `MTKView` unless all of these are true: the environment is enabled, the user hasn't paused it, the displays are awake, and the window is at least partly visible. When rendering resumes it calls `resetClock()`, so time spent paused doesn't count as world time.

## Where future phases plug in

- **Phase 2:** more fields in `EnvironmentState` for geometry, particles, lighting and atmosphere; more passes alongside `OrganicPass`; GPU particle compute passes.
- **Phase 3:** an `Audio/` module (capture with ScreenCaptureKit, FFT with vDSP, feature extraction) running off the main thread and publishing `AudioFeatures`.
- **Phase 4:** a `BehaviorEngine` between `AudioFeatures` and `EnvironmentState`.
- **Phase 5:** `DesktopManager` manages one window per display, all sharing one `WorldSimulation` and `RenderContext`.
