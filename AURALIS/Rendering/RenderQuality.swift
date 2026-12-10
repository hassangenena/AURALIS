/// Rendering cost knobs. Phase 1 ships one tuned preset; Phase 5 exposes
/// Low / Medium / High in Settings.
struct RenderQuality: Equatable, Sendable {
    /// Fraction of the display's native pixel resolution to render at. The
    /// window server upscales the drawable to fill the screen.
    var renderScale: Double
    /// Upper bound on sphere-tracing iterations per pixel.
    var maxRaymarchSteps: Int
    /// Target frame rate. A wallpaper does not need 60 FPS to look fluid
    /// because all motion is slow; 30 halves GPU and power cost.
    var framesPerSecond: Int

    /// Phase 1 default, tuned for an M1 MacBook Air.
    static let standard = RenderQuality(renderScale: 0.375, maxRaymarchSteps: 56, framesPerSecond: 30)
}
