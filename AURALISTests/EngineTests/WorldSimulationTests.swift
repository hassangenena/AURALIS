import Testing
import simd
@testable import AURALIS

@MainActor
struct WorldSimulationTests {
    @Test func firstAdvanceOnlyEstablishesTheClock() {
        let simulation = WorldSimulation(seed: 1)
        let state = simulation.advance(to: 100)
        #expect(state.worldTime == 0)
        #expect(state.frameIndex == 0)
    }

    @Test func advancesByWallClockDelta() {
        let simulation = WorldSimulation(seed: 1)
        simulation.advance(to: 10)
        let state = simulation.advance(to: 10.05)
        #expect(abs(state.worldTime - 0.05) < 1e-9)
        #expect(state.frameIndex == 1)
    }

    @Test func clampsLongGapsSoTheWorldNeverTeleports() {
        let simulation = WorldSimulation(seed: 1)
        simulation.advance(to: 0)
        let state = simulation.advance(to: 3600)  // e.g. waking from an hour of sleep
        #expect(abs(state.worldTime - WorldSimulation.maximumStep) < 1e-9)
    }

    @Test func resetClockExcludesPausedTime() {
        let simulation = WorldSimulation(seed: 1)
        simulation.advance(to: 0)
        simulation.advance(to: 0.05)
        let beforePause = simulation.state.worldTime
        simulation.resetClock()                  // pause…
        simulation.advance(to: 500)              // …resume much later
        #expect(simulation.state.worldTime == beforePause)
        simulation.advance(to: 500.05)
        #expect(abs(simulation.state.worldTime - (beforePause + 0.05)) < 1e-9)
    }

    @Test func ignoresBackwardsTimestamps() {
        let simulation = WorldSimulation(seed: 1)
        simulation.advance(to: 10)
        let state = simulation.advance(to: 9)
        #expect(state.worldTime == 0)
    }

    @Test func sameSeedAndTimestampsGiveIdenticalStates() {
        let a = WorldSimulation(seed: 42)
        let b = WorldSimulation(seed: 42)
        for i in 0..<100 {
            a.advance(to: Double(i) / 30)
            b.advance(to: Double(i) / 30)
        }
        #expect(a.state == b.state)
    }

    @Test func differentSeedsGiveDifferentWorlds() {
        #expect(WorldSimulation(seed: 1).state.seed != WorldSimulation(seed: 2).state.seed)
    }

    @Test func cameraMovesContinuously() {
        let simulation = WorldSimulation(seed: 7)
        simulation.advance(to: 0)
        var previous = simulation.state.camera.position
        var largestJump: Float = 0
        for frame in 1...3000 {  // 100 s at 30 FPS
            simulation.advance(to: Double(frame) / 30)
            let position = simulation.state.camera.position
            largestJump = max(largestJump, simd_distance(previous, position))
            previous = position
        }
        // A wallpaper camera must drift, never jump. 0.05 world units per frame
        // is ~1.5 units/s, far above the rig's actual speed.
        #expect(largestJump < 0.05)
        #expect(largestJump > 0)
    }
}
