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
    /// Music's influence on the world (Phase 4). Audio only bends values the
    /// simulation chose itself; see `BehaviorOutput.apply`.
    private var behavior = BehaviorEngine()
    /// The world's own visual values, before audio modulation.
    private let autonomous: EnvironmentState
    /// Supplies the latest smoothed audio features, or nil when there is no
    /// usable audio. Read once per step on the main thread.
    var audioFeed: (@MainActor () -> AudioFeatures?)?
    /// What the BehaviorEngine produced on the latest step (diagnostics).
    var behaviorOutput: BehaviorOutput { behavior.output }
    /// The user's visual controls (5.1), applied after audio.
    private(set) var visualSettings = VisualSettings.standard

    func setVisualSettings(_ settings: VisualSettings) {
        visualSettings = settings.clamped()
        behavior.setSensitivity(visualSettings.effectiveAudioSensitivity)
        behavior.setReactivity(Float(visualSettings.reactivity))
    }

    /// Longest wall-clock gap the BehaviorEngine treats as continuous.
    static let maximumBehaviorStep: Double = 0.25

    init(seed: UInt32 = UInt32.random(in: 0...9999)) {
        var initial = EnvironmentState()
        // Map the integer seed into a float offset used inside noise lookups.
        initial.seed = Float(seed % 10_000) * 0.137
        state = initial
        autonomous = initial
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
        // Audio first: it may change how fast world time runs this step.
        if wallDelta > 0 {
            behavior.update(features: audioFeed?(), dt: min(wallDelta, Self.maximumBehaviorStep))
        }
        var output = behavior.output
        // The camera-movement control also scales the music's camera moves.
        output[.cameraFloat] *= Float(visualSettings.cameraMovement)
        output[.cameraPunch] *= Float(visualSettings.cameraMovement)
        state.evolutionSpeed = autonomous.evolutionSpeed * (1 + output[.evolutionSpeed])
        let step = min(wallDelta, Self.maximumStep) * Double(state.evolutionSpeed) * visualSettings.movementSpeed

        state.worldTime += step
        state.deltaTime = step
        state.frameIndex &+= 1
        // Clocks music can speed up: integrated, so a change of rate never
        // makes the surface or the camera jump. Without audio they advance
        // exactly with world time.
        state.surfaceTime += step * output.rate(.surfaceMotion)
        state.cameraTime += step * output.rate(.cameraMotion) * visualSettings.cameraMovement
        // Ease the framing toward the layout's subject position (~4 s time
        // constant, in wall-clock terms of the step).
        let blend = Float(1 - exp(-step / Self.framingTimeConstant))
        state.framing += (state.composition.subjectPosition - state.framing) * blend
        state.camera = cameraRig.camera(at: state.cameraTime, framing: state.framing, aspect: state.composition.aspect)
        state.structures = worldGenerator.structures(at: state.worldTime)
        state.lighting = lightingCycle.lighting(at: state.worldTime)
        // Audio bends the values the world chose this step.
        output.apply(base: autonomous, to: &state)
        visualSettings.apply(to: &state)
        return state
    }

    /// Replaces the music-to-visual mapping without disturbing the world.
    func setBehaviorMapping(_ configuration: MappingConfiguration) {
        behavior.setConfiguration(configuration)
    }

    /// How quickly the framing follows a new layout (seconds).
    nonisolated static let framingTimeConstant: Double = 4

    /// Sets the screen layout to compose for (calm zones, subject placement).
    /// The camera framing eases toward it over a few seconds. Before the
    /// first frame it applies immediately, so launch does not start with a pan.
    func setComposition(_ layout: CompositionLayout) {
        state.composition = layout
        if lastTimestamp == nil && state.frameIndex == 0 {
            state.framing = layout.subjectPosition
            state.camera = cameraRig.camera(at: state.cameraTime, framing: state.framing, aspect: layout.aspect)
        }
    }

    /// The camera at the current moment for another view of the same world
    /// (5.2: one per display). Same drift, float and push as the main
    /// camera, framed for that display's layout.
    func camera(framing: SIMD2<Float>, aspect: Float) -> CameraState {
        var camera = cameraRig.camera(at: state.cameraTime, framing: framing, aspect: aspect)
        camera.position += CameraFloat.offset(amplitude: state.cameraFloat, time: state.cameraTime)
        camera.position += CameraPunch.offset(amount: state.cameraPunch, camera: camera)
        return camera
    }

    /// The current moment as seen on one display (5.2): its composition,
    /// its eased framing and its camera; everything else is shared.
    func state(for view: ViewComposition) -> EnvironmentState {
        var viewState = state
        viewState.composition = view.layout
        viewState.framing = view.framing
        viewState.camera = camera(framing: view.framing, aspect: view.layout.aspect)
        return viewState
    }

    /// Forgets the previous timestamp so the next `advance` call starts a new
    /// continuous segment. Call this when resuming from pause so the paused
    /// duration is not counted as world time.
    func resetClock() {
        lastTimestamp = nil
    }
}
