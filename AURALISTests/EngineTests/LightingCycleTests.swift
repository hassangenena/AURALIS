import Testing
import simd
@testable import AURALIS

/// Rules of the lighting rig and palette cycle (milestone 2.4, TD-014): it is
/// deterministic, never jumps, stays in a dark and valid range, and moves on
/// to a different mood every segment.
struct LightingCycleTests {
    private let seeds: [UInt32] = [0, 1, 27, 512, 4096, 9999]

    @Test func lightingIsDeterministic() {
        #expect(LightingCycle(seed: 27).lighting(at: 777) == LightingCycle(seed: 27).lighting(at: 777))
    }

    @Test func lightingChangesSmoothly() {
        // At 4 FPS sampling, no colour may move by more than a small fraction
        // of its range, and the key light must drift slowly.
        for seed in seeds {
            let cycle = LightingCycle(seed: seed)
            var previous = cycle.lighting(at: 0)
            for time in stride(from: 0.25, through: 3600, by: 0.25) {
                let current = cycle.lighting(at: time)
                for (a, b) in zip(current.palette.allColors, previous.palette.allColors) {
                    #expect(simd_reduce_max(simd_abs(a - b)) < 0.004, "seed \(seed): colour jump at t=\(time)")
                }
                #expect(abs(current.palette.fogDensity - previous.palette.fogDensity) < 0.0002,
                        "seed \(seed): fog density jump at t=\(time)")
                #expect(abs(current.palette.scattering - previous.palette.scattering) < 0.0001,
                        "seed \(seed): scattering jump at t=\(time)")
                let turn = acos(min(simd_dot(current.keyDirection, previous.keyDirection), 1))
                #expect(turn < 0.002, "seed \(seed): key light jumped \(turn) rad at t=\(time)")
                previous = current
            }
        }
    }

    @Test func lightingStaysInRange() {
        for seed in seeds {
            let cycle = LightingCycle(seed: seed)
            for time in stride(from: 0.0, through: 6000, by: 13) {
                let lighting = cycle.lighting(at: time)
                #expect(abs(simd_length(lighting.keyDirection) - 1) < 1e-4)
                // Key light always comes from above (0.62…1.02 rad elevation).
                #expect(lighting.keyDirection.y > 0.55)
                for color in lighting.palette.allColors {
                    #expect(simd_reduce_min(color) >= 0 && simd_reduce_max(color) <= 1)
                }
                // Fog stays a veil, never a wall; scattering stays a glow.
                #expect(lighting.palette.fogDensity > 0.04 && lighting.palette.fogDensity < 0.11)
                #expect(lighting.palette.scattering >= 0 && lighting.palette.scattering <= 0.01)
                // The background stays dark so the desktop remains calm.
                #expect(simd_reduce_max(lighting.palette.skyHigh) < 0.02)
            }
        }
    }

    @Test func moodsChangeEverySegmentAndAllAppear() {
        for seed in seeds {
            let cycle = LightingCycle(seed: seed)
            let indices = (0..<LightingCycle.moods.count).map { cycle.moodIndex(segment: $0) }
            #expect(Set(indices).count == LightingCycle.moods.count, "seed \(seed): \(indices)")
            for segment in -3..<20 {
                #expect(cycle.moodIndex(segment: segment) != cycle.moodIndex(segment: segment + 1))
            }
        }
    }
}
