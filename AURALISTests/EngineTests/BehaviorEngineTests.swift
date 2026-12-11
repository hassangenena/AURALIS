import Foundation
import Metal
import ImageIO
import Testing
@testable import AURALIS

/// Milestone 4.1: the BehaviorEngine's continuous layer and its wiring.
struct BehaviorEngineTests {
    static let frame = 1.0 / 60

    /// Smoothed features of loud, full-spectrum music.
    static var music: AudioFeatures {
        var f = AudioFeatures()
        f.isSilent = false
        f.loudnessDB = -14
        f.bands = FrequencyBands([0.6, 0.7, 0.5, 0.5, 0.5, 0.55])
        f.brightness = 0.6
        f.spectralFlux = 0.4
        f.energyVariation = 0.3
        return f
    }

    static func run(_ engine: inout BehaviorEngine, _ features: AudioFeatures?, seconds: Double) -> BehaviorOutput {
        var output = engine.output
        for _ in 0..<Int(seconds / frame) { output = engine.update(features: features, dt: frame) }
        return output
    }

    @Test func withoutAudioTheWorldIsUntouched() {
        var engine = BehaviorEngine()
        let output = Self.run(&engine, nil, seconds: 10)
        #expect(output == .neutral)
        let silent = Self.run(&engine, AudioFeatures.silent, seconds: 10)
        for target in VisualTarget.allCases { #expect(silent[target] == 0) }
        #expect(silent.presence == 0)
    }

    @Test func musicRaisesEveryTargetWithinItsRange() {
        var engine = BehaviorEngine()
        let output = Self.run(&engine, Self.music, seconds: 30)
        #expect(output.presence > 0.99)
        for target in VisualTarget.allCases {
            #expect(output[target] > 0, "\(target)")
            #expect(target.range.contains(output[target]), "\(target)")
        }
    }

    @Test func largeScaleGeometryRespondsSlowerThanParticles() {
        var settled = BehaviorEngine()
        let final = Self.run(&settled, Self.music, seconds: 40)
        var engine = BehaviorEngine()
        // Presence is shared, so compare how far each target has come after
        // 3 s relative to where it settles.
        let early = Self.run(&engine, Self.music, seconds: 3)
        let particles = early[.particleFlow] / final[.particleFlow]
        let geometry = early[.deformation] / final[.deformation]
        let speed = early[.evolutionSpeed] / final[.evolutionSpeed]
        #expect(particles > geometry)
        #expect(geometry > speed)
    }

    @Test func theWorldEasesBackWhenMusicStops() {
        var engine = BehaviorEngine()
        let playing = Self.run(&engine, Self.music, seconds: 30)
        // One second after the music stops most of the influence remains:
        // no snapping back.
        let justAfter = Self.run(&engine, AudioFeatures.silent, seconds: 1)
        #expect(justAfter[.deformation] > playing[.deformation] * 0.5)
        let later = Self.run(&engine, AudioFeatures.silent, seconds: 40)
        for target in VisualTarget.allCases { #expect(abs(later[target]) < 0.01, "\(target)") }
    }

    @Test func noTargetJumpsBetweenFrames() {
        // Start, stop and restart music abruptly; each frame's change must
        // stay small (continuity, spec §5).
        var engine = BehaviorEngine()
        var previous = engine.output
        var largest: Float = 0
        for segment in [Self.music, AudioFeatures.silent, Self.music] as [AudioFeatures] {
            for _ in 0..<Int(8 / Self.frame) {
                let output = engine.update(features: segment, dt: Self.frame)
                for target in VisualTarget.allCases { largest = max(largest, abs(output[target] - previous[target])) }
                previous = output
            }
        }
        #expect(largest < 0.02, "largest per-frame change \(largest)")
    }

    @Test func offsetsAreClampedToEachTargetsRange() {
        var configuration = MappingConfiguration.standard
        configuration.routes = configuration.routes.map { var r = $0; r.amount *= 50; return r }
        var engine = BehaviorEngine(configuration: configuration)
        let output = Self.run(&engine, Self.music, seconds: 30)
        for target in VisualTarget.allCases { #expect(output[target] <= target.range.upperBound) }
        #expect(output[.particleFlow] == VisualTarget.particleFlow.range.upperBound)
    }

    @Test func sensitivityScalesTheInfluence() {
        var off = MappingConfiguration.standard
        off.sensitivity = 0
        var muted = BehaviorEngine(configuration: off)
        #expect(Self.run(&muted, Self.music, seconds: 20).offsets.allSatisfy { $0 == 0 })
        var half = MappingConfiguration.standard
        half.sensitivity = 0.5
        var halfEngine = BehaviorEngine(configuration: half)
        var fullEngine = BehaviorEngine()
        let h = Self.run(&halfEngine, Self.music, seconds: 20)[.exposure]
        let f = Self.run(&fullEngine, Self.music, seconds: 20)[.exposure]
        #expect(abs(h - f / 2) < 1e-4)
    }

    @Test func sameInputGivesSameOutput() {
        var a = BehaviorEngine(), b = BehaviorEngine()
        for step in 0..<600 {
            let features: AudioFeatures? = step % 200 < 120 ? Self.music : nil
            #expect(a.update(features: features, dt: Self.frame) == b.update(features: features, dt: Self.frame))
        }
    }

    @Test func frameRateDoesNotChangeTheResponse() {
        var at60 = BehaviorEngine(), at30 = BehaviorEngine()
        for _ in 0..<300 { at60.update(features: Self.music, dt: 1.0 / 60) }
        for _ in 0..<150 { at30.update(features: Self.music, dt: 1.0 / 30) }
        for target in VisualTarget.allCases { #expect(abs(at60.output[target] - at30.output[target]) < 1e-4) }
    }

    @Test func mappingRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(MappingConfiguration.standard)
        let decoded = try JSONDecoder().decode(MappingConfiguration.self, from: data)
        #expect(decoded == .standard)
    }
}

@MainActor
struct BehaviorWiringTests {
    @Test func musicBendsTheSimulationsOwnValues() {
        let simulation = WorldSimulation(seed: 3)
        simulation.audioFeed = { BehaviorEngineTests.music }
        var time = 0.0
        simulation.advance(to: time)
        for _ in 0..<(20 * 60) { time += 1.0 / 60; simulation.advance(to: time) }
        let state = simulation.state
        #expect(state.particleFlow > 1.2)
        #expect(state.deformationAmount > 1.1)
        #expect(state.evolutionSpeed > 1.05)
        #expect(state.exposure > 1.0)
        // A faster world: more world time than wall time passed.
        #expect(state.worldTime > 20.2)
    }

    @Test func withoutAudioTheWorldKeepsEvolvingOnItsOwn() {
        let simulation = WorldSimulation(seed: 3)
        simulation.audioFeed = { nil }
        var time = 0.0
        simulation.advance(to: time)
        for _ in 0..<(10 * 60) { time += 1.0 / 60; simulation.advance(to: time) }
        let state = simulation.state
        let defaults = EnvironmentState()
        #expect(abs(state.worldTime - 10) < 1e-6)
        #expect(state.particleFlow == defaults.particleFlow)
        #expect(state.deformationAmount == defaults.deformationAmount)
        #expect(state.exposure == defaults.exposure)
    }

    @Test func aSecondDisplayInTheSameInstantDoesNotDoubleStep() {
        let simulation = WorldSimulation(seed: 3)
        simulation.audioFeed = { BehaviorEngineTests.music }
        simulation.advance(to: 0)
        simulation.advance(to: 1.0 / 60)
        let once = simulation.behaviorOutput
        simulation.advance(to: 1.0 / 60)
        #expect(simulation.behaviorOutput == once)
    }
}

/// The same moment of the world rendered without and with settled music:
/// the frames must differ, the musical one a little brighter. With
/// AURALIS_RENDER_DIR set, both are written as PNGs for inspection.
@MainActor
struct BehaviorRenderTests {
    static let width = 480, height = 300

    @Test func musicVisiblyChangesTheSameMoment() throws {
        var engine = BehaviorEngine()
        for _ in 0..<(30 * 60) { engine.update(features: BehaviorEngineTests.music, dt: 1.0 / 60) }
        var calm = EnvironmentState()
        calm.worldTime = 40
        calm.seed = 3.7
        calm.camera = AutonomousCameraRig().camera(at: calm.worldTime)
        var musical = calm
        engine.output.apply(base: calm, to: &musical)

        let context = try RenderContext()
        let calmPixels = try render(calm, context)
        let musicalPixels = try render(musical, context)
        func mean(_ p: [UInt8]) -> Double { Double(p.reduce(0) { $0 + Int($1) }) / Double(p.count) }
        let changed = zip(calmPixels, musicalPixels).filter { abs(Int($0) - Int($1)) > 6 }.count
        #expect(changed > calmPixels.count / 50, "changed \(changed)")
        #expect(mean(musicalPixels) > mean(calmPixels))
        if let directory = ProcessInfo.processInfo.environment["AURALIS_RENDER_DIR"] {
            try write(calmPixels, to: "\(directory)/behavior-calm.png")
            try write(musicalPixels, to: "\(directory)/behavior-music.png")
        }
    }

    private func render(_ state: EnvironmentState, _ context: RenderContext) throws -> [UInt8] {
        // A fresh renderer per frame so particle history is identical.
        let renderer = try FrameRenderer(context: context, quality: .standard)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderContext.outputPixelFormat, width: Self.width, height: Self.height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(context.device.makeTexture(descriptor: descriptor))
        var step = state
        // Let particles flow for a moment so particle speed shows.
        for frame in 0..<30 {
            step.deltaTime = 1.0 / 30
            step.worldTime = state.worldTime + Double(frame) / 30
            let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
            try renderer.encodeFrame(into: commandBuffer, state: step, output: texture)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            #expect(commandBuffer.error == nil)
        }
        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        texture.getBytes(&bytes, bytesPerRow: Self.width * 4,
                         from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return bytes
    }

    private func write(_ bgra: [UInt8], to path: String) throws {
        let provider = try #require(CGDataProvider(data: Data(bgra) as CFData))
        let image = try #require(CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: Self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
