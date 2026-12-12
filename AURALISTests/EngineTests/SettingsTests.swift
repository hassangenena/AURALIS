import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
@testable import AURALIS

/// Milestone 5.1: settings persistence, quality presets, visual controls.
struct SettingsTests {
    @Test func presetsOrderTheirCost() {
        let low = QualityPreset.low.quality, medium = QualityPreset.medium.quality, high = QualityPreset.high.quality
        #expect(medium == .standard)
        #expect(low.renderScale < medium.renderScale && medium.renderScale < high.renderScale)
        #expect(low.maxRaymarchSteps < medium.maxRaymarchSteps && medium.maxRaymarchSteps < high.maxRaymarchSteps)
        #expect(low.particleCount < medium.particleCount && medium.particleCount < high.particleCount)
        #expect(QualityPreset.allCases.allSatisfy { (30...60).contains($0.quality.framesPerSecond) })
    }

    @Test func settingsRoundTripThroughDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "auralis.tests.\(UUID().uuidString)"))
        #expect(AppSettings.load(from: defaults) == .standard)   // nothing stored yet
        var settings = AppSettings()
        settings.quality = .high
        settings.visual.deformation = 0.4
        settings.visual.glowEnabled = false
        settings.save(to: defaults)
        #expect(AppSettings.load(from: defaults) == settings)
    }

    @Test func olderOrEditedSettingsLoadSafely() throws {
        let defaults = try #require(UserDefaults(suiteName: "auralis.tests.\(UUID().uuidString)"))
        // Missing keys keep defaults; out-of-range values are clamped.
        defaults.set(Data(#"{"quality":"low","visual":{"deformation":9,"lighting":-3}}"#.utf8), forKey: AppSettings.defaultsKey)
        let loaded = AppSettings.load(from: defaults)
        #expect(loaded.quality == .low)
        #expect(loaded.visual.deformation == 1.5)
        #expect(loaded.visual.lighting == 0.5)
        #expect(loaded.visual.movementSpeed == 1)
        #expect(loaded.visual.particlesEnabled)
        // Unreadable data falls back to the defaults.
        defaults.set(Data("not json".utf8), forKey: AppSettings.defaultsKey)
        #expect(AppSettings.load(from: defaults) == .standard)
    }

    static func sampleState() -> EnvironmentState {
        var state = EnvironmentState()
        state.worldTime = 40
        state.surfaceTime = 40
        state.seed = 3.7
        state.camera = AutonomousCameraRig().camera(at: 40)
        state.lighting = LightingCycle(seed: 7).lighting(at: 40)
        return state
    }

    @Test func standardControlsChangeNothing() {
        var state = Self.sampleState()
        let before = state
        VisualSettings.standard.apply(to: &state)
        #expect(state == before)
    }

    @Test func eachControlDoesWhatItSays() {
        let base = Self.sampleState()
        func applied(_ change: (inout VisualSettings) -> Void) -> EnvironmentState {
            var settings = VisualSettings.standard
            change(&settings)
            var state = base
            settings.apply(to: &state)
            return state
        }
        #expect(applied { $0.deformation = 0 }.deformationAmount == 0)
        #expect(applied { $0.deformation = 1.5; $0.overallIntensity = 1.5 }.warpAmount <= VisualSettings.maximumWarp)
        #expect(applied { $0.glowEnabled = false }.bloomStrength == 0)
        #expect(applied { $0.particlesEnabled = false }.particleDensity == 0)
        #expect(applied { $0.particleDensity = 0.5 }.particleDensity == 0.5)
        let foggy = applied { $0.atmosphereEnabled = false }.lighting.palette
        #expect(foggy.fogDensity == 0 && foggy.scattering == 0)
        #expect(applied { $0.lighting = 1.5 }.exposure > base.exposure)
        let grey = applied { $0.colorVariation = 0 }.lighting.palette.keyColor
        #expect(abs(grey.x - grey.y) < 1e-5 && abs(grey.y - grey.z) < 1e-5)
    }

    @MainActor
    @Test func speedCameraAndSensitivityReachTheSimulation() {
        func run(_ settings: VisualSettings) -> WorldSimulation {
            let simulation = WorldSimulation(seed: 5)
            simulation.setVisualSettings(settings)
            simulation.audioFeed = { BehaviorEngineTests.music }
            var time = 0.0
            simulation.advance(to: time)
            for _ in 0..<(20 * 30) { time += 1.0 / 30; simulation.advance(to: time) }
            return simulation
        }
        let normal = run(.standard)
        var fast = VisualSettings.standard
        fast.movementSpeed = 2
        #expect(abs(run(fast).state.worldTime / normal.state.worldTime - 2) < 0.01)
        var still = VisualSettings.standard
        still.cameraMovement = 0
        #expect(run(still).state.cameraTime == 0)
        var deaf = VisualSettings.standard
        deaf.audioSensitivity = 0
        let output = run(deaf).behaviorOutput
        #expect(VisualTarget.allCases.allSatisfy { output[$0] == 0 })
        #expect(normal.behaviorOutput[.particleFlow] > 0.1)
    }

    @Test func densityPicksTheActiveShareOfTheBuffer() {
        #expect(FrameRenderer.activeParticles(capacity: 24_000, density: 1) == 24_000)
        #expect(FrameRenderer.activeParticles(capacity: 24_000, density: 0.25) == 6_000)
        #expect(FrameRenderer.activeParticles(capacity: 24_000, density: 0) == 0)
        #expect(FrameRenderer.activeParticles(capacity: 24_000, density: 3) == 24_000)
    }
}

/// GPU checks for 5.1: every preset renders, extreme controls stay clean,
/// density and systems change the image, live quality switching works.
struct SettingsRenderTests {
    static let width = 480, height = 300

    static func render(_ state: EnvironmentState, quality: RenderQuality, context: RenderContext) throws -> [UInt8] {
        let renderer = try FrameRenderer(context: context, quality: quality)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderContext.outputPixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(context.device.makeTexture(descriptor: descriptor))
        var step = state
        for frame in 0..<20 {
            step.deltaTime = 1.0 / 30
            step.worldTime = state.worldTime + Double(frame) / 30
            let commandBuffer = try #require(context.commandQueue.makeCommandBuffer())
            try renderer.encodeFrame(into: commandBuffer, state: step, output: texture)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            #expect(commandBuffer.error == nil)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    static func mean(_ pixels: [UInt8]) -> Double { Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count) }

    static func write(_ bgra: [UInt8], name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["AURALIS_RENDER_DIR"] else { return }
        let provider = try #require(CGDataProvider(data: Data(bgra) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = URL(fileURLWithPath: "\(directory)/\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test(arguments: QualityPreset.allCases)
    func everyPresetRenders(preset: QualityPreset) throws {
        let pixels = try Self.render(SettingsTests.sampleState(), quality: preset.quality, context: try RenderContext())
        let mean = Self.mean(pixels)
        #expect(mean > 8 && mean < 120, "mean \(mean)")
        try Self.write(pixels, name: "quality-\(preset.rawValue)")
    }

    @Test func extremeControlsOnTopOfExtremeMusicStayClean() throws {
        var extreme = BehaviorOutput()
        for target in VisualTarget.allCases { extreme[target] = target.range.upperBound }
        let base = SettingsTests.sampleState()
        var state = base
        extreme.apply(base: base, to: &state)
        var settings = VisualSettings.standard
        settings.overallIntensity = 1.5
        settings.deformation = 1.5
        settings.lighting = 1.5
        settings.colorVariation = 1.5
        settings.apply(to: &state)
        let pixels = try Self.render(state, quality: .standard, context: try RenderContext())
        let mean = Self.mean(pixels)
        #expect(mean > 10 && mean < 150, "mean \(mean)")
        try Self.write(pixels, name: "settings-extreme")
    }

    @Test func turningSystemsOffChangesTheImage() throws {
        let context = try RenderContext()
        let base = SettingsTests.sampleState()
        let full = try Self.render(base, quality: .standard, context: context)
        var minimal = VisualSettings.standard
        minimal.particlesEnabled = false
        minimal.glowEnabled = false
        minimal.atmosphereEnabled = false
        var state = base
        minimal.apply(to: &state)
        let bare = try Self.render(state, quality: .standard, context: context)
        let changed = zip(full, bare).filter { abs(Int($0) - Int($1)) > 6 }.count
        #expect(changed > full.count / 20, "changed \(changed)")
        try Self.write(bare, name: "settings-systems-off")
    }

    @MainActor
    @Test func qualitySwitchesLive() throws {
        let renderer = try MetalRenderer(context: try RenderContext(), simulation: WorldSimulation(seed: 1),
                                         performance: PerformanceMonitor())
        let view = renderer.makeView(frame: CGRect(x: 0, y: 0, width: 400, height: 250))
        try renderer.setQuality(QualityPreset.high.quality)
        #expect(renderer.quality == QualityPreset.high.quality)
        #expect(view.renderScale == QualityPreset.high.quality.renderScale)
        try renderer.setQuality(QualityPreset.low.quality)
        #expect(view.preferredFramesPerSecond == QualityPreset.low.quality.framesPerSecond)
        #expect(view.renderScale == QualityPreset.low.quality.renderScale)
    }
}
