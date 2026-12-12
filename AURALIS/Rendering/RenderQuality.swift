/// Rendering cost knobs, chosen through three presets (spec §8, 5.1).
struct RenderQuality: Equatable, Sendable {
    /// Fraction of the display's native pixel resolution to render at. The
    /// window server upscales the drawable to fill the screen.
    var renderScale: Double
    /// Upper bound on sphere-tracing iterations per pixel.
    var maxRaymarchSteps: Int
    /// Target frame rate. A wallpaper does not need 60 FPS to look fluid
    /// because all motion is slow; 30 halves GPU and power cost.
    var framesPerSecond: Int
    /// Number of simulated particles.
    var particleCount: Int
    /// Gaussian sigma (in quarter-resolution texels) of the bloom blur.
    var bloomSigma: Float

    /// Default, tuned for an M1 MacBook Air (see DEVELOPMENT_LOG.md).
    static let standard = RenderQuality(renderScale: 0.375, maxRaymarchSteps: 56, framesPerSecond: 30,
                                        particleCount: 24_000, bloomSigma: 4)
}

/// The three user-facing quality presets. All run at 30 FPS: motion is slow
/// enough that 60 adds power cost without a visible gain, and High's pixel
/// count would not fit a 60 FPS budget on the M1 target.
enum QualityPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case low, medium, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    var summary: String {
        switch self {
        case .low: "Lower resolution, fewer particles, shorter ray marching. Least power."
        case .medium: "Balanced resolution and particle density. Recommended on an M1 MacBook Air."
        case .high: "Higher resolution, more particles and surface detail. Most GPU work."
        }
    }

    var quality: RenderQuality {
        switch self {
        // Fewer ray-march steps simplify surfaces (fine detail and far
        // forms resolve less); the soft imagery hides 0.3 scale well.
        case .low: RenderQuality(renderScale: 0.3, maxRaymarchSteps: 40, framesPerSecond: 30,
                                 particleCount: 12_000, bloomSigma: 3.5)
        case .medium: .standard
        case .high: RenderQuality(renderScale: 0.5, maxRaymarchSteps: 72, framesPerSecond: 30,
                                  particleCount: 40_000, bloomSigma: 4.5)
        }
    }
}
