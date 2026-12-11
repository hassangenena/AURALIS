import Foundation
import simd

/// One organic structure in the world at a moment in time.
struct StructureState: Equatable, Sendable {
    enum Layer: Equatable, Sendable {
        /// The central organism the camera orbits. Always present.
        case anchor
        /// Small forms drifting close to the anchor, inside the particle field.
        case satellite
        /// Medium forms beyond the camera orbit.
        case middle
        /// Large, hazy forms far in the background.
        case distant
    }

    var layer: Layer
    /// WorldGenerator slot this structure occupies (stable across frames).
    var slot: Int
    /// World-space centre.
    var center: SIMD3<Float>
    /// Uniform scale relative to the anchor organism.
    var scale: Float
    /// 0 = absent, 1 = fully formed. Drives emergence and dissolution.
    var presence: Float
    /// Offset into the noise fields, so every structure has its own shape.
    var seed: Float
    /// Surface-detail amount (lower for distant forms: a level of detail).
    var detail: Float
    /// How far the lobes orbit from the core (1 = nominal, the maximum: the
    /// anchor's lobes already reach the bounding radius at 1).
    var lobeSpread: Float
    /// Surface material family (milestone 2.4). Fixed for a structure's whole
    /// life: it changes only when the slot is reborn while invisible.
    var material: MaterialFamily
    /// Where the body colour sits between the palette's two body colours (0…1).
    var tint: Float

    /// The central organism: origin, unit scale, always fully present.
    static let anchor = StructureState(layer: .anchor, slot: 0, center: .zero, scale: 1, presence: 1,
                                       seed: 0, detail: 1, lobeSpread: 1, material: .pearl, tint: 0)

    /// Conservative radius that contains the structure's surface.
    /// Must match `kOrganismBoundingRadius` (3) in Shaders/Organism.h.
    var boundingRadius: Float { 3 * scale }
}

/// How a structure's surface responds to light (TD-014). The renderer turns a
/// family plus the current palette into concrete material constants.
enum MaterialFamily: Int, CaseIterable, Equatable, Sendable {
    /// Soft, translucent body with a pearlescent sheen (the anchor's material).
    case pearl
    /// Nearly clear: dark body, strong transmission, sharp highlights, vivid film.
    case glass
    /// Matte, dense body with a soft velvet sheen at grazing angles.
    case velvet
    /// Translucent body with slowly pulsing bioluminescent patches.
    case luminous
}

/// Lays out the structures of the world (milestone 2.3, TD-013).
///
/// Stateless: the layout is a pure function of `(seed, time)`. That keeps it
/// deterministic, testable, and immune to pauses, sleep and clock resets.
///
/// Each non-anchor slot runs an endless life cycle of `period` seconds:
/// emerge (≈15%) → fully formed → dissolve (≈15%) → absent (10%). A new
/// placement is drawn from a hash of (seed, slot, generation), which only
/// changes while the slot is absent, so structures never pop or jump.
struct WorldGenerator: Sendable {
    let seed: UInt32

    /// The slots, in drawing order. Count must stay ≤ kAuralisMaxStructures.
    static let slots: [Slot] = [
        Slot(layer: .anchor, period: 0, indexInLayer: 0),
        Slot(layer: .satellite, period: 260, indexInLayer: 0),
        Slot(layer: .satellite, period: 335, indexInLayer: 1),
        Slot(layer: .middle, period: 310, indexInLayer: 0),
        Slot(layer: .middle, period: 395, indexInLayer: 1),
        Slot(layer: .distant, period: 430, indexInLayer: 0),
        Slot(layer: .distant, period: 530, indexInLayer: 1),
    ]

    struct Slot: Sendable {
        var layer: StructureState.Layer
        /// Length of one life cycle in seconds (0 = permanent).
        var period: Double
        /// Index among slots of the same layer; picks an azimuth half so
        /// the two slots of a layer stay on opposite sides of the world.
        var indexInLayer: Int
    }

    // Life-cycle phases, as fractions of a slot's period.
    static let emergeEnd = 0.15
    static let dissolveStart = 0.75
    static let dissolveEnd = 0.90

    /// All structures with presence > 0 at `time`, anchor first.
    func structures(at time: Double) -> [StructureState] {
        Self.slots.enumerated().compactMap { index, slot in
            structure(slot: slot, slotIndex: index, time: time)
        }
    }

    /// Presence 0…1 for a position `cycle` (0…1) within a life cycle.
    static func presence(cycle: Double) -> Float {
        let emerge = smoothstep(0, emergeEnd, cycle)
        let dissolve = smoothstep(dissolveStart, dissolveEnd, cycle)
        return Float(emerge * (1 - dissolve))
    }

    private func structure(slot: Slot, slotIndex: Int, time: Double) -> StructureState? {
        guard slot.layer != .anchor else {
            return StructureState.anchor
        }
        // Stagger slots so they do not all appear at once; the offset is per
        // session, so a fresh launch starts with a partly populated world.
        let offset = Self.unit(seed, UInt64(slotIndex), 0xFFFF) * slot.period
        let cyclePosition = (time + offset) / slot.period
        let generation = UInt64(max(0, floor(cyclePosition)))
        let presence = Self.presence(cycle: cyclePosition - floor(cyclePosition))
        guard presence > 0.001 else { return nil }

        let r = { (salt: UInt64) in Float(Self.unit(seed, UInt64(slotIndex), generation &* 16 &+ salt)) }

        // Spread the layers around the world: each layer starts at its own
        // azimuth, and its two slots take opposite halves of the circle.
        let layerAzimuth: Float
        let distance, elevation, scale, detail, drift: Float
        switch slot.layer {
        case .satellite:
            // Kept off the camera's elevation band (±0.24 rad) and outside
            // the anchor's surface, so the camera never flies into one.
            layerAzimuth = 0
            distance = 3.4 + 0.4 * r(1)
            elevation = (r(2) < 0.5 ? -1 : 1) * (0.32 + 0.38 * r(3))
            scale = 0.22 + 0.08 * r(4)
            detail = 1
            drift = 0.012
        case .middle:
            layerAzimuth = .pi / 3
            // Bounds (nearest 6.15) stay outside the camera orbit (≤ 6.0 with the
            // 2.6 size-compensating dolly) and inside 14.35.
            distance = 9 + 2.5 * r(1)
            elevation = (r(2) * 2 - 1) * 0.55
            scale = 0.7 + 0.25 * r(4)
            detail = 0.8
            drift = 0.004
        case .distant:
            layerAzimuth = 2 * .pi / 3
            // Bounds start beyond 14.9, so they never meet the middle layer.
            distance = 21.5 + 5.5 * r(1)
            elevation = (r(2) * 2 - 1) * 0.45
            scale = 1.6 + 0.6 * r(4)
            detail = 0.5
            drift = 0.0015
        case .anchor:
            return nil  // handled above
        }
        let material = Self.materialFamily(layer: slot.layer, roll: Double(r(8)))
        let half = Float(slot.indexInLayer)
        let azimuth = layerAzimuth + (half + 0.1 + 0.8 * r(5)) * .pi + drift * Float(time)
        let center = SIMD3<Float>(distance * cos(elevation) * sin(azimuth),
                                  distance * sin(elevation),
                                  distance * cos(elevation) * cos(azimuth))
        return StructureState(layer: slot.layer, slot: slotIndex, center: center, scale: scale, presence: presence,
                              seed: 1 + 97 * r(6), detail: detail, lobeSpread: 0.75 + 0.25 * r(7),
                              material: material, tint: r(9))
    }

    /// Picks a material family. Weights favour clear and glowing forms close
    /// to the anchor (where their detail reads) and dense silhouettes far away
    /// (where transmission and fine glints are lost in the fog).
    static func materialFamily(layer: StructureState.Layer, roll: Double) -> MaterialFamily {
        // Cumulative weights in MaterialFamily order: pearl, glass, velvet, luminous.
        let weights: [Double]
        switch layer {
        case .anchor: return .pearl
        case .satellite: weights = [0.20, 0.35, 0.10, 0.35]
        case .middle: weights = [0.30, 0.25, 0.25, 0.20]
        case .distant: weights = [0.35, 0.10, 0.45, 0.10]
        }
        var accumulated = 0.0
        for (family, weight) in zip(MaterialFamily.allCases, weights) {
            accumulated += weight
            if roll < accumulated { return family }
        }
        return .pearl
    }

    // MARK: Helpers

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Deterministic uniform value in [0, 1) from three integers (SplitMix64).
    static func unit(_ seed: UInt32, _ a: UInt64, _ b: UInt64) -> Double {
        var z = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 ^ a &* 0xBF58_476D_1CE4_E5B9 ^ b &* 0x94D0_49BB_1331_11EB
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
