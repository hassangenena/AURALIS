import MetalKit
import QuartzCore
import OSLog

/// Drives the on-screen views (one per display since 5.2): steps the shared
/// world simulation and encodes each view's frame. Owns no window or
/// desktop logic. Every view shows the same moment of the same world; each
/// has its own composition (framing, calm zones, aspect) when one is set.
@MainActor
final class MetalRenderer: NSObject, MTKViewDelegate {
    let context: RenderContext
    let simulation: WorldSimulation
    let performance: PerformanceMonitor
    private var frameRenderer: FrameRenderer
    private(set) var quality: RenderQuality
    /// Views made by this renderer, so a quality change reaches them.
    private var views: [WeakView] = []
    private struct WeakView { weak var view: AuralisMetalView? }
    /// Per-view composition (5.2), keyed by the view's identity.
    private var compositions: [ObjectIdentifier: ViewComposition] = [:]
    /// The view whose frames feed the FPS figure (the first one shown), so
    /// several displays do not add up to a higher frame rate. GPU time is
    /// recorded for every view (per display frame).
    private weak var metricsView: AuralisMetalView?

    private static let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Rendering")

    init(context: RenderContext, simulation: WorldSimulation, performance: PerformanceMonitor, quality: RenderQuality = .standard) throws {
        self.context = context
        self.simulation = simulation
        self.performance = performance
        self.frameRenderer = try FrameRenderer(context: context, quality: quality)
        self.quality = quality
        super.init()
    }

    /// Creates a view configured for this renderer.
    func makeView(frame: NSRect) -> AuralisMetalView {
        let view = AuralisMetalView(frame: frame, device: context.device)
        view.colorPixelFormat = RenderContext.outputPixelFormat
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = quality.framesPerSecond
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.renderScale = quality.renderScale
        view.delegate = self
        views.removeAll { $0.view == nil }
        views.append(WeakView(view: view))
        if metricsView == nil { metricsView = view }
        return view
    }

    /// Sets the layout `view` composes for (5.2). The view's framing eases
    /// toward it; a view seen for the first time starts framed on it.
    func setComposition(_ layout: CompositionLayout, for view: AuralisMetalView) {
        let key = ObjectIdentifier(view)
        if var existing = compositions[key] {
            existing.setLayout(layout)
            compositions[key] = existing
        } else {
            compositions[key] = ViewComposition(layout: layout)
        }
        simulation.setComposition(layout)   // single-view fallback and tests
    }

    /// Forgets a view that is going away.
    func removeView(_ view: AuralisMetalView) {
        compositions[ObjectIdentifier(view)] = nil
        views.removeAll { $0.view == nil || $0.view === view }
        if metricsView === view { metricsView = views.compactMap(\.view).first }
    }

    /// Number of live views (diagnostics).
    var viewCount: Int { views.compactMap(\.view).count }

    /// Switches quality live (5.1). Builds new GPU resources first, so a
    /// failure leaves the current quality running. Particles respawn.
    func setQuality(_ newQuality: RenderQuality) throws {
        guard newQuality != quality else { return }
        let replacement = try FrameRenderer(context: context, quality: newQuality)
        frameRenderer = replacement
        quality = newQuality
        for case let view? in views.map(\.view) {
            view.preferredFramesPerSecond = newQuality.framesPerSecond
            view.renderScale = newQuality.renderScale
        }
        performance.reset()
        Self.logger.info("Quality → scale \(newQuality.renderScale), \(newQuality.maxRaymarchSteps) steps, \(newQuality.particleCount) particles")
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        Self.logger.debug("Drawable size → \(Int(size.width))×\(Int(size.height))")
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        // Each display's link calls this; the shared simulation advances by
        // whatever time passed since any view last drew.
        var state = simulation.advance(to: now)
        let key = ObjectIdentifier(view)
        if var composition = compositions[key] {
            composition.advance(toWorldTime: state.worldTime)
            compositions[key] = composition
            state = simulation.state(for: composition)
        }

        guard let drawable = view.currentDrawable,
              let commandBuffer = context.commandQueue.makeCommandBuffer() else {
            return  // No drawable this tick (e.g. window off-screen); try next frame.
        }
        commandBuffer.label = "AURALIS frame"

        do {
            try frameRenderer.encodeFrame(into: commandBuffer, state: state, output: drawable.texture)
        } catch {
            Self.logger.error("Frame encoding failed: \(String(describing: error), privacy: .public)")
            return
        }
        let size = view.drawableSize

        let monitor = performance
        commandBuffer.addCompletedHandler { buffer in
            if let error = buffer.error {
                Logger(subsystem: "local.auralis.AURALIS", category: "Rendering")
                    .error("GPU frame failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            monitor.recordGPUDuration(seconds: buffer.gpuEndTime - buffer.gpuStartTime)
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()

        if view === metricsView || metricsView == nil {
            performance.recordFrame(at: now, renderWidth: Int(size.width), renderHeight: Int(size.height))
        }
    }
}

/// MTKView that keeps its drawable at `renderScale` × native pixels.
///
/// With `autoResizeDrawable` off, the CAMetalLayer stretches the smaller
/// drawable to the view bounds. Raymarching cost scales with pixel count, so
/// 0.5 scale on a Retina panel is ~4× cheaper than native, and the soft,
/// atmospheric imagery hides the reduced resolution well.
final class AuralisMetalView: MTKView {
    var renderScale: Double = 1 {
        didSet { updateDrawableSize() }
    }

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        autoResizeDrawable = false
        layer?.isOpaque = true
        layer?.magnificationFilter = .linear
        updateDrawableSize()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let scale = backingScale * max(0.25, min(renderScale, 1))
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()),
                          height: max(1, (bounds.height * scale).rounded()))
        if drawableSize != size { drawableSize = size }
    }
}
