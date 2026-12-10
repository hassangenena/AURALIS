import Metal
import OSLog

/// Errors raised while setting up the GPU. Each case is surfaced to the user
/// (menu bar status) rather than crashing the app.
enum RenderSetupError: Error, CustomStringConvertible {
    case noMetalDevice
    case commandQueueCreationFailed
    case shaderLibraryUnavailable(underlying: Error?)
    case shaderFunctionMissing(name: String)
    case pipelineCreationFailed(underlying: Error)

    var description: String {
        switch self {
        case .noMetalDevice: "No Metal-capable GPU was found."
        case .commandQueueCreationFailed: "Could not create a Metal command queue."
        case .shaderLibraryUnavailable(let error): "Shader library unavailable: \(error.map { "\($0)" } ?? "default.metallib missing")"
        case .shaderFunctionMissing(let name): "Shader function '\(name)' not found in the library."
        case .pipelineCreationFailed(let error): "Render pipeline creation failed: \(error)"
        }
    }
}

/// Long-lived GPU objects shared by every view and render pass.
///
/// Creating pipelines is expensive (shader compilation), so this is built once
/// at launch and reused for all displays.
final class RenderContext: @unchecked Sendable {
    // @unchecked: MTLDevice / MTLCommandQueue / pipeline states are documented
    // as thread-safe, and every stored property is immutable after init.

    /// The format all render targets use. sRGB so shaders can output linear light.
    static let colorPixelFormat: MTLPixelFormat = .bgra8Unorm_srgb

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let organicPipeline: MTLRenderPipelineState

    private static let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Rendering")

    init(device providedDevice: MTLDevice? = nil, bundle: Bundle = .main) throws {
        guard let device = providedDevice ?? MTLCreateSystemDefaultDevice() else {
            throw RenderSetupError.noMetalDevice
        }
        guard let queue = device.makeCommandQueue() else {
            throw RenderSetupError.commandQueueCreationFailed
        }
        queue.label = "AURALIS main queue"

        let library: MTLLibrary
        do {
            library = try device.makeDefaultLibrary(bundle: bundle)
        } catch {
            throw RenderSetupError.shaderLibraryUnavailable(underlying: error)
        }

        self.device = device
        self.commandQueue = queue
        self.organicPipeline = try Self.makeOrganicPipeline(device: device, library: library)
        Self.logger.info("Metal ready on \(device.name, privacy: .public)")
    }

    private static func makeOrganicPipeline(device: MTLDevice, library: MTLLibrary) throws -> MTLRenderPipelineState {
        let vertexName = "auralis_fullscreenVertex"
        let fragmentName = "auralis_organicFragment"
        guard let vertexFunction = library.makeFunction(name: vertexName) else {
            throw RenderSetupError.shaderFunctionMissing(name: vertexName)
        }
        guard let fragmentFunction = library.makeFunction(name: fragmentName) else {
            throw RenderSetupError.shaderFunctionMissing(name: fragmentName)
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Organic raymarch"
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat

        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RenderSetupError.pipelineCreationFailed(underlying: error)
        }
    }
}
