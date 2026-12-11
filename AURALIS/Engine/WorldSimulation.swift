import Foundation

/// Advances the procedural world independently of audio and of any display.
///
/// The renderer calls `advance(to:)` once per frame with a monotonic timestamp.
/// The simulation converts wall-clock deltas into world time, clamps long gaps
/// (sleep, pause, debugger stops) so the world never "teleports", and updates
/// the autonomous camera drift.
///
/// One simulation instance is shared by every display so all screens show the
/// same moment of the same world.
@MainActor
final class WorldSimulation {
    /// Longest wall-clock gap treated as continuous motion. Anything longer
    /// (e.g. waking from sleep) advances the world by only this much.
    static let maximumStep: Double = 1.0 / 15.0

    private(set) var state: EnvironmentState
    private var lastTimestamp: Double?
    private let cameraRig: AutonomousCameraRig
    private let worldGenerator: WorldGenerator
    private let lightingCycle: LightingCycle

    init(seed: UInt32 = UInt32.random(in: 0...9999)) {
        var initial = EnvironmentState()
        // Map the integer seed into a float offset used inside noise lookups.
        initial.seed = Float(seed % 10_000) * 0.137
        state = initial
        cameraRig = AutonomousCameraRig(phaseOffset: Double(initial.seed))
        worldGenerator = WorldGenerator(seed: seed)
        lightingCycle = LightingCycle(seed: seed)
        state.camera = cameraRig.camera(at: 0)
        state.structures = worldGenerator.structures(at: 0)
        state.lighting = lightingCycle.lighting(at: 0)
    }

    /// Steps the world to `timestamp` (seconds, any monotonic clock).
    /// Returns the updated state for convenience.
    @discardableResult
    func advance(to timestamp: Double) -> EnvironmentState {
        defer { lastTimestamp = timestamp }
        guard let last = lastTimestamp else {
            state.deltaTime = 0
            return state
        }

        let wallDelta = max(0, timestamp - last)
        let step = min(wallDelta, Self.maximumStep) * Double(state.evolutionSpeed)

        state.worldTime += step
        state.deltaTime = step
        state.frameIndex &+= 1
        // Ease the framing toward the layout's subject position (~4 s time
        // constant, in wall-clock terms of the step).
        let blend = Float(1 - exp(-step / Self.framingTimeConstant))
        state.framing += (state.composition.subjectPosition - state.framing) * blend
        state.camera = cameraRig.camera(at: state.worldTime, framing: state.framing, aspect: state.composition.aspect)
        state.structures = worldGenerator.structures(at: state.worldTime)
        state.lighting = lightingCycle.lighting(at: state.worldTime)
        return state
    }

    /// How quickly the framing follows a new layout (seconds).
    static let framingTimeConstant: Double = 4

    /// Sets the screen layout to compose for (calm zones, subject placement).
    /// The camera framing eases toward it over a few seconds. Before the
    /// first frame it applies immediately, so launch does not start with a pan.
    func setComposition(_ layout: CompositionLayout) {
        state.composition = layout
        if lastTimestamp == nil && state.frameIndex == 0 {
            state.framing = layout.subjectPosition
            state.camera = cameraRig.camera(at: state.worldTime, framing: state.framing, aspect: layout.aspect)
        }
    }

    /// Forgets the previous timestamp so the next `advance` call starts a new
    /// continuous segment. Call this when resuming from pause so the paused
    /// duration is not counted as world time.
    func resetClock() {
        lastTimestamp = nil
    }
}
