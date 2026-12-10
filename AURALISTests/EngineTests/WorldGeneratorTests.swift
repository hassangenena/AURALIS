import Testing
import simd
@testable import AURALIS

/// Rules of the world layout (milestone 2.3, TD-013): the anchor is permanent,
/// structures fade in and out without popping or jumping, never crowd each
/// other, and never touch the camera's path.
struct WorldGeneratorTests {
    private let seeds: [UInt32] = [0, 1, 27, 512, 4096, 9999]

    @Test func anchorIsAlwaysFirstAndFullyPresent() {
        for seed in seeds {
            for time in stride(from: 0.0, through: 3000, by: 37) {
                let structures = WorldGenerator(seed: seed).structures(at: time)
                #expect(structures.first == StructureState.anchor)
                #expect(structures.count <= Int(kAuralisMaxStructures))
                #expect(structures.allSatisfy { $0.presence > 0 && $0.presence <= 1 })
                #expect(structures.allSatisfy { $0.lobeSpread <= 1 })
            }
        }
    }

    @Test func layoutIsDeterministic() {
        let a = WorldGenerator(seed: 27), b = WorldGenerator(seed: 27)
        #expect(a.structures(at: 123.4) == b.structures(at: 123.4))
        #expect(a.structures(at: 1000) != WorldGenerator(seed: 28).structures(at: 1000))
    }

    @Test func presenceFollowsTheLifeCycle() {
        #expect(WorldGenerator.presence(cycle: 0) == 0)
        #expect(WorldGenerator.presence(cycle: 0.5) == 1)
        #expect(WorldGenerator.presence(cycle: 0.95) == 0)   // absent gap
        #expect(WorldGenerator.presence(cycle: 0.07) > 0 && WorldGenerator.presence(cycle: 0.07) < 1)
    }

    @Test func structuresNeverPopOrJump() {
        // Sample at 30 FPS-ish resolution over a long span: presence changes
        // smoothly, and a visible structure only drifts slowly. A new placement
        // may only happen while its slot is absent.
        let step = 0.25
        for seed in seeds {
            let generator = WorldGenerator(seed: seed)
            var previous: [Int: StructureState] = [:]
            for time in stride(from: 0.0, through: 2400, by: step) {
                var current: [Int: StructureState] = [:]
                for structure in generator.structures(at: time) {
                    current[structure.slot] = structure
                    if let before = previous[structure.slot] {
                        #expect(abs(structure.presence - before.presence) < 0.01)
                        #expect(simd_distance(structure.center, before.center) < 0.02,
                                "slot \(structure.slot) jumped at t=\(time)")
                        // Materials change only on rebirth, never while visible.
                        #expect(structure.material == before.material && structure.tint == before.tint,
                                "slot \(structure.slot) changed material at t=\(time)")
                    } else {
                        // Appearing: must start (almost) invisible.
                        #expect(structure.presence < 0.01 || time == 0,
                                "slot \(structure.slot) popped in at t=\(time) with presence \(structure.presence)")
                    }
                }
                for (slot, before) in previous where current[slot] == nil {
                    #expect(before.presence < 0.01, "slot \(slot) vanished at t=\(time)")
                }
                previous = current
            }
        }
    }

    @Test func structuresKeepClearOfCameraAndEachOther() {
        for seed in seeds {
            let generator = WorldGenerator(seed: seed)
            // Same rig phase as WorldSimulation uses for this seed.
            let rig = AutonomousCameraRig(phaseOffset: Double(Float(seed % 10_000) * 0.137))
            for time in stride(from: 0.0, through: 3000, by: 1.5) {
                let camera = rig.camera(at: time).position
                let structures = generator.structures(at: time)
                for s in structures {
                    #expect(simd_distance(camera, s.center) > s.boundingRadius + 0.05,
                            "seed \(seed) t=\(time): camera inside \(s.layer) bounds")
                }
                let others = structures.filter { $0.layer != .anchor }
                for (i, a) in others.enumerated() {
                    for b in others[(i + 1)...] {
                        #expect(simd_distance(a.center, b.center) > a.boundingRadius + b.boundingRadius,
                                "seed \(seed) t=\(time): slots \(a.slot) and \(b.slot) overlap")
                    }
                }
            }
        }
    }

    @Test func materialsVaryAcrossTheWorld() {
        #expect(StructureState.anchor.material == .pearl)
        var seen = Set<Int>()
        for seed in seeds {
            for time in stride(from: 0.0, through: 6000, by: 60) {
                for s in WorldGenerator(seed: seed).structures(at: time) {
                    seen.insert(s.material.rawValue)
                    #expect(s.tint >= 0 && s.tint <= 1)
                    if s.layer == .anchor { #expect(s.material == .pearl) }
                }
            }
        }
        #expect(seen.count == MaterialFamily.allCases.count, "families seen: \(seen.sorted())")
    }
}
