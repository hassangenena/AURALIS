import Foundation
import Metal
import Testing
import simd
@testable import AURALIS

/// Milestone 5.2: several displays share one world, each with its own
/// composition. Window placement itself needs real displays (checked live).
@MainActor
struct MultiDisplayTests {
    /// A wide screen with a tall Dock zone on the left: the subject moves right.
    static var wideWithDock: CompositionLayout {
        var layout = CompositionLayout()
        layout.aspect = 2.4
        layout.zones = [.init(minX: 0, minY: 0, maxX: 0.3, maxY: 1, kind: .dock)]
        return layout
    }

    @Test func aNewViewStartsFramedAndEasesToANewLayout() {
        var view = ViewComposition(layout: .unconstrained)
        #expect(view.framing == CompositionLayout.unconstrained.subjectPosition)
        let target = Self.wideWithDock.subjectPosition
        #expect(target != view.framing)
        view.setLayout(Self.wideWithDock)
        view.advance(toWorldTime: 10)                 // first call only sets the reference
        #expect(view.framing == CompositionLayout.unconstrained.subjectPosition)
        for frame in 1...120 { view.advance(toWorldTime: 10 + Double(frame) / 30) }   // 4 s = one time constant
        let start = CompositionLayout.unconstrained.subjectPosition
        let expected = start + (target - start) * Float(1 - exp(-1.0))
        #expect(simd_distance(view.framing, expected) < 1e-4)
    }

    @Test func viewsShareTheMomentButFrameItForTheirOwnScreen() {
        let simulation = WorldSimulation(seed: 7)
        simulation.setComposition(.unconstrained)
        var time = 0.0
        for _ in 0..<90 { simulation.advance(to: time); time += 1.0 / 30 }
        let main = simulation.state
        let side = simulation.state(for: ViewComposition(layout: Self.wideWithDock))
        // Same moment of the same world.
        #expect(side.worldTime == main.worldTime)
        #expect(side.structures == main.structures)
        #expect(side.lighting == main.lighting)
        // Its own composition and camera.
        #expect(side.composition == Self.wideWithDock)
        #expect(side.camera != main.camera)
        // A view composed like the main one gets the main camera.
        let same = simulation.state(for: ViewComposition(layout: main.composition))
        #expect(simd_distance(same.camera.position, main.camera.position) < 1e-4)
        #expect(simd_distance(same.camera.target, main.camera.target) < 1e-4)
    }

    @Test func theCameraPushReachesEveryView() {
        let simulation = WorldSimulation(seed: 7)
        var music = BehaviorEngineTests.music
        music.kick = 1
        simulation.audioFeed = { music }
        var time = 0.0
        for _ in 0..<60 { simulation.advance(to: time); time += 1.0 / 30 }
        #expect(simulation.state.cameraPunch > 0.05)
        // A view composed like the main one gets exactly the main camera,
        // which carries the push (applied by BehaviorOutput.apply).
        let main = simulation.state
        let same = simulation.state(for: ViewComposition(layout: main.composition)).camera
        #expect(simd_distance(same.position, main.camera.position) < 1e-4)
        // And the push moves each view's camera toward its own target.
        let side = simulation.state(for: ViewComposition(layout: Self.wideWithDock)).camera
        let offset = CameraPunch.offset(amount: simulation.state.cameraPunch, camera: side)
        #expect(simd_length(offset) > 0)
    }

    @Test func framesOfDifferentSizesKeepTheirOwnTargets() throws {
        let context = try RenderContext()
        let renderer = try FrameRenderer(context: context, quality: .standard)
        func texture(_ width: Int, _ height: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: RenderContext.outputPixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget]
            descriptor.storageMode = .private
            return try #require(context.device.makeTexture(descriptor: descriptor))
        }
        let a = try texture(320, 200), b = try texture(400, 170)
        for _ in 0..<3 {
            for output in [a, b] {
                let buffer = try #require(context.commandQueue.makeCommandBuffer())
                try renderer.encodeFrame(into: buffer, state: SettingsTests.sampleState(), output: output)
                buffer.commit()
                buffer.waitUntilCompleted()
                #expect(buffer.error == nil)
            }
        }
        #expect(renderer.cachedTargetCount == 2)
    }

    @Test func viewsAreTrackedAndForgotten() throws {
        let renderer = try MetalRenderer(context: try RenderContext(), simulation: WorldSimulation(seed: 1),
                                         performance: PerformanceMonitor())
        let first = renderer.makeView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let second = renderer.makeView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        renderer.setComposition(.unconstrained, for: first)
        renderer.setComposition(Self.wideWithDock, for: second)
        #expect(renderer.viewCount == 2)
        renderer.removeView(first)
        #expect(renderer.viewCount == 1)
        // Quality changes still reach the remaining view.
        try renderer.setQuality(QualityPreset.low.quality)
        #expect(second.renderScale == QualityPreset.low.quality.renderScale)
    }

    @Test func disabledDisplaysPersistAndDefaultToNone() throws {
        let defaults = try #require(UserDefaults(suiteName: "auralis.tests.displays"))
        defaults.removePersistentDomain(forName: "auralis.tests.displays")
        var settings = AppSettings()
        settings.disabledDisplays = ["37D8832A-2D66-02CA-B9F7-8F30A301B230"]
        settings.save(to: defaults)
        #expect(AppSettings.load(from: defaults).disabledDisplays == settings.disabledDisplays)
        let old = Data(#"{"quality":"high"}"#.utf8)
        #expect(try JSONDecoder().decode(AppSettings.self, from: old).disabledDisplays.isEmpty)
        defaults.removePersistentDomain(forName: "auralis.tests.displays")
    }
}
