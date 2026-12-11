import CoreGraphics
import Testing
import simd
@testable import AURALIS

/// Milestone 2.6 (TD-016): calm zones and subject placement from the screen.
struct CompositionLayoutTests {
    private let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func zone(_ layout: CompositionLayout, _ kind: CompositionLayout.ZoneKind) -> CompositionLayout.Zone? {
        layout.zones.first { $0.kind == kind }
    }

    @Test func menuBarDockAndIconsFromABottomDockScreen() throws {
        let layout = CompositionLayout.typicalLaptop
        #expect(abs(layout.aspect - 1.6) < 1e-6)

        let menu = try #require(zone(layout, .menuBar))       // top 24 pt
        #expect(menu.minY == 0 && abs(menu.maxY - 24.0 / 900) < 1e-6 && menu.width == 1)
        let dock = try #require(zone(layout, .dock))          // bottom 70 pt
        #expect(abs(dock.minY - 830.0 / 900) < 1e-6 && dock.maxY == 1 && dock.width == 1)
        let icons = try #require(zone(layout, .desktopIcons)) // right band, between the bars
        #expect(icons.maxX == 1 && abs(icons.width - 226.0 / 1440) < 1e-6)
        #expect(abs(icons.minY - menu.maxY) < 1e-6 && abs(icons.maxY - dock.minY) < 1e-6)
        #expect(zone(layout, .stageManager) == nil)
    }

    @Test func subjectMovesIntoTheOpenArea() {
        let subject = CompositionLayout.typicalLaptop.subjectPosition
        // Icons on the right: the subject shifts left by the band's half-width.
        #expect(abs(subject.x - (-226.0 / 1440)) < 1e-4)
        // Bars: the 70 pt Dock outweighs the 24 pt menu bar, so slightly up.
        #expect(subject.y > 0 && subject.y < 0.06)
        #expect(CompositionLayout.unconstrained.subjectPosition == .zero)
    }

    @Test func dockOnTheLeftIsFoundAndStageManagerPushesRight() throws {
        let layout = CompositionLayout.make(frame: frame,
                                            visibleFrame: CGRect(x: 80, y: 0, width: 1360, height: 876),
                                            iconBandWidth: 200, stageManagerWidth: 190)
        let dock = try #require(zone(layout, .dock))
        #expect(dock.minX == 0 && abs(dock.maxX - 80.0 / 1440) < 1e-6 && dock.height > 0.9)
        #expect(zone(layout, .stageManager) != nil)
        #expect(layout.zones.count == 4)
        // Left: Dock + strip (270 pt); right: icons (200 pt). Net shift to the right.
        #expect(layout.subjectPosition.x > 0)
    }

    @Test func degenerateInputsAreSafe() {
        #expect(CompositionLayout.make(frame: .zero, visibleFrame: .zero, iconBandWidth: 200,
                                       stageManagerWidth: 0) == .unconstrained)
        // Hidden Dock and menu bar: only the icon band.
        let bare = CompositionLayout.make(frame: frame, visibleFrame: frame, iconBandWidth: 0, stageManagerWidth: 0)
        #expect(bare.zones.isEmpty && bare.subjectPosition == .zero)
        // An absurd icon band is capped, and the subject never leaves ±0.35.
        let wide = CompositionLayout.make(frame: frame, visibleFrame: frame, iconBandWidth: 5000, stageManagerWidth: 0)
        #expect(wide.zones.allSatisfy { $0.width <= 0.4 + 1e-6 })
        #expect(abs(wide.subjectPosition.x) <= CompositionLayout.maxSubjectOffset)
    }

    @Test func iconBandWidthFollowsFinderSettingsWithinLimits() {
        #expect(DesktopLayoutReader.bandWidth(iconSize: 60, gridSpacing: 24) == 226)
        #expect(DesktopLayoutReader.bandWidth(iconSize: 16, gridSpacing: 0) == 120)
        #expect(DesktopLayoutReader.bandWidth(iconSize: 512, gridSpacing: 100) == 280)
    }

    @MainActor @Test func compositionEasesInWithoutJumps() {
        let simulation = WorldSimulation(seed: 7)
        simulation.setComposition(.typicalLaptop)       // before the first frame: immediate
        #expect(simulation.state.framing == CompositionLayout.typicalLaptop.subjectPosition)

        simulation.advance(to: 0)
        var previous = simulation.state.camera.position
        var previousTarget = simulation.state.camera.target
        var largestJump: Float = 0
        for frame in 1...900 {
            if frame == 300 { simulation.setComposition(.unconstrained) }   // e.g. Dock hidden
            simulation.advance(to: Double(frame) / 30)
            largestJump = max(largestJump, simd_distance(previous, simulation.state.camera.position),
                              simd_distance(previousTarget, simulation.state.camera.target))
            previous = simulation.state.camera.position
            previousTarget = simulation.state.camera.target
        }
        #expect(largestJump < 0.05)
        // 20 s after the change (5 time constants) the framing has arrived.
        #expect(simd_length(simulation.state.framing) < 0.01)
    }
}
