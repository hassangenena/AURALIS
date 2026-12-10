import Metal
import OSLog

/// Errors raised while setting up the GPU. Each case is surfaced to the user
/// (menu bar status) rather than crashing the app.
enum RenderSetupError: Error, CustomStringConvertible {
    case noMetalDevice
    case commandQueueCreationFailed
    case shaderLibraryUnavailable(underlying: Error?)
    case shaderFunctionMissing(name: String)
    case pipelineCreationFailed(label: String, underlying: Error)
    case resourceAllocationFailed(String)

    var description: String {
        switch self {
        case .noMetalDevice: "No Metal-capable GPU was found."
        case .commandQueueCreationFailed: "Could not create a Metal command queue."
        case .shaderLibraryUnavailable(let error): "Shader library unavailable: \(error.map { "\($0)" } ?? "default.metallib missing")"
        case .shaderFunctionMissing(let name): "Shader function '\(name)' not found in the library."
        case .pipelineCreationFailed(let label, let error): "Pipeline '\(label)' creation failed: \(error)"
        case .resourceAllocationFailed(let what): "GPU allocation failed: \(what)"
        }
    }
}

/// Long-lived GPU objects shared by every view and pass: device, queue and
/// the compiled shader library, plus helpers to build pipelines from it.
final class RenderContext: @unchecked Sendable {
    // @unchecked: MTLDevice / MTLCommandQueue / MTLLibrary are documented as
    // thread-safe, and every stored property is immutable after init.

    /// Final output format. sRGB so shaders can output linear light.
    static let outputPixelFormat: MTLPixelFormat = .bgra8Unorm_srgb
    /// Intermediate scene radiance: half floats hold HDR highlights for bloom.
    static let hdrPixelFormat: MTLPixelFormat = .rgba16Float
    /// Scene depth: distance along the view ray.
    static let depthPixelFormat: MTLPixelFormat = .r32Float

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let library: MTLLibrary

    private static let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Rendering")

    init(device providedDevice: MTLDevice? = nil, bundle: Bundle = .main) throws {
        guard let device = providedDevice ?? MTLCreateSystemDefaultDevice() else {
            throw RenderSetupError.noMetalDevice
        }
        guard let queue = device.makeCommandQueue() else {
            throw RenderSetupError.commandQueueCreationFailed
        }
        queue.label = "AURALIS main queue"
        do {
            library = try device.makeDefaultLibrary(bundle: bundle)
        } catch {
            throw RenderSetupError.shaderLibraryUnavailable(underlying: error)
        }
        self.device = device
        self.commandQueue = queue
        Self.logger.info("Metal ready on \(device.name, privacy: .public)")
    }

    func function(named name: String) throws -> MTLFunction {
        guard let function = library.makeFunction(name: name) else {
            throw RenderSetupError.shaderFunctionMissing(name: name)
        }
        return function
    }

    /// Builds a render pipeline. `additive` enables ONE + ONE blending on
    /// attachment 0 (used for particles accumulating light).
    func makeRenderPipeline(label: String,
                            vertex: String,
                            fragment: String,
                            colorFormats: [MTLPixelFormat],
                            additive: Bool = false) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = label
        descriptor.vertexFunction = try function(named: vertex)
        descriptor.fragmentFunction = try function(named: fragment)
        for (index, format) in colorFormats.enumerated() {
            descriptor.colorAttachments[index].pixelFormat = format
        }
        if additive, let attachment = descriptor.colorAttachments[0] {
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .zero
            attachment.destinationAlphaBlendFactor = .one
        }
        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RenderSetupError.pipelineCreationFailed(label: label, underlying: error)
        }
    }

    func makeComputePipeline(function name: String) throws -> MTLComputePipelineState {
        do {
            return try device.makeComputePipelineState(function: try function(named: name))
        } catch let error as RenderSetupError {
            throw error
        } catch {
            throw RenderSetupError.pipelineCreationFailed(label: name, underlying: error)
        }
    }
}
