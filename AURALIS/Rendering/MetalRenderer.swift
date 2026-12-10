import MetalKit
import QuartzCore
import OSLog

/// Drives one on-screen view: steps the shared world simulation and encodes
/// the frame. Owns no window or desktop logic.
@MainActor
final class MetalRenderer: NSObject, MTKViewDelegate {
    let context: RenderContext
    let simulation: WorldSimulation
    let performance: PerformanceMonitor
    private let organicPass: OrganicPass
    private(set) var quality: RenderQuality

    private static let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Rendering")

    init(context: RenderContext, simulation: WorldSimulation, performance: PerformanceMonitor, quality: RenderQuality = .standard) {
        self.context = context
        self.simulation = simulation
        self.performance = performance
        self.organicPass = OrganicPass(context: context)
        self.quality = quality
        super.init()
    }

    /// Creates a view configured for this renderer.
    func makeView(frame: NSRect) -> AuralisMetalView {
        let view = AuralisMetalView(frame: frame, device: context.device)
        view.colorPixelFormat = RenderContext.colorPixelFormat
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = quality.framesPerSecond
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.renderScale = quality.renderScale
        view.delegate = self
        return view
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        Self.logger.debug("Drawable size → \(Int(size.width))×\(Int(size.height))")
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let state = simulation.advance(to: now)

        guard let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = context.commandQueue.makeCommandBuffer() else {
            return  // No drawable this tick (e.g. window off-screen); try next frame.
        }
        commandBuffer.label = "AURALIS frame"

        // The full-screen triangle writes every pixel, so skip clearing.
        passDescriptor.colorAttachments[0].loadAction = .dontCare

        let size = view.drawableSize
        let targetSize = SIMD2<Float>(Float(size.width), Float(size.height))
        guard organicPass.encode(into: commandBuffer, passDescriptor: passDescriptor,
                                 state: state, targetSize: targetSize, quality: quality) else {
            Self.logger.error("Failed to create render encoder")
            return
        }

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

        performance.recordFrame(at: now, renderWidth: Int(size.width), renderHeight: Int(size.height))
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
