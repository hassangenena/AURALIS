import Testing
import simd
@testable import AURALIS

struct CameraTests {
    private func isOrthonormal(_ basis: CameraBasis) -> Bool {
        let tolerance: Float = 1e-4
        return abs(simd_length(basis.forward) - 1) < tolerance
            && abs(simd_length(basis.right) - 1) < tolerance
            && abs(simd_length(basis.up) - 1) < tolerance
            && abs(simd_dot(basis.forward, basis.right)) < tolerance
            && abs(simd_dot(basis.forward, basis.up)) < tolerance
            && abs(simd_dot(basis.right, basis.up)) < tolerance
    }

    @Test func basisLooksAtTarget() {
        let camera = CameraState(position: [0, 0, 5], target: [0, 0, 0])
        let basis = CameraBasis(camera: camera)
        #expect(isOrthonormal(basis))
        #expect(simd_distance(basis.forward, [0, 0, -1]) < 1e-5)
        #expect(simd_distance(basis.up, [0, 1, 0]) < 1e-5)
        #expect(simd_distance(basis.right, [1, 0, 0]) < 1e-5)  // right-handed
    }

    @Test func basisSurvivesLookingStraightDown() {
        let camera = CameraState(position: [0, 5, 0], target: [0, 0, 0])
        let basis = CameraBasis(camera: camera)
        #expect(isOrthonormal(basis))
        #expect(!basis.right.x.isNaN)
    }

    @Test func basisSurvivesCoincidentPositionAndTarget() {
        let basis = CameraBasis(camera: CameraState(position: .zero, target: .zero))
        #expect(isOrthonormal(basis))
    }

    @Test(arguments: [0.0, 17.3, 1_000.0, 86_400.0])
    func autonomousRigStaysInAViewableShell(time: Double) {
        let camera = AutonomousCameraRig().camera(at: time)
        let distance = simd_length(camera.position)
        // Outside the organism's bounding sphere (radius 3), and inside every
        // middle-layer structure's bounds (≥ 6.15, WorldGenerator).
        #expect(distance >= 5.1 - 1e-4 && distance <= 6.0 + 1e-4)
        #expect(isOrthonormal(CameraBasis(camera: camera)))
    }

    /// Particles (rasterised with the matrices) and the organism (raymarched
    /// from the basis) must agree: a point on the ray through NDC (x, y) has
    /// to project back to (x, y).
    @Test(arguments: [(Float(0.0), Float(0.0)), (0.5, -0.3), (-0.9, 0.8)])
    func projectionMatchesRaymarchRays(ndcX: Float, ndcY: Float) {
        let camera = AutonomousCameraRig().camera(at: 42)
        let basis = CameraBasis(camera: camera)
        let tanHalfFov = tan(camera.verticalFieldOfView * 0.5)
        let aspect: Float = 1.6
        let direction = simd_normalize(basis.forward + ndcX * aspect * tanHalfFov * basis.right + ndcY * tanHalfFov * basis.up)
        let point = camera.position + direction * 3.7

        let viewProjection = CameraMath.perspective(tanHalfFov: tanHalfFov, aspect: aspect, near: 0.05, far: 100)
            * CameraMath.viewMatrix(position: camera.position, basis: basis)
        let clip = viewProjection * SIMD4(point, 1)
        #expect(abs(clip.x / clip.w - ndcX) < 1e-4)
        #expect(abs(clip.y / clip.w - ndcY) < 1e-4)
        let depth = clip.z / clip.w
        #expect(depth > 0 && depth < 1, "point in front of the camera must have depth in (0, 1)")
    }

    // MARK: Composition (milestone 2.6)

    /// Where the world origin (the anchor) lands on screen, in NDC.
    private func projectedAnchor(_ camera: CameraState, aspect: Float) -> SIMD2<Float> {
        let basis = CameraBasis(camera: camera)
        let tanHalfFov = tan(camera.verticalFieldOfView * 0.5)
        let viewProjection = CameraMath.perspective(tanHalfFov: tanHalfFov, aspect: aspect, near: 0.05, far: 100)
            * CameraMath.viewMatrix(position: camera.position, basis: basis)
        let clip = viewProjection * SIMD4<Float>(0, 0, 0, 1)
        return SIMD2(clip.x, clip.y) / clip.w
    }

    @Test(arguments: [SIMD2<Float>(0, 0), SIMD2(-0.16, 0.03), SIMD2(0.3, -0.2)])
    func anchorStaysAtTheFramingPointOverADay(framing: SIMD2<Float>) {
        let rig = AutonomousCameraRig(phaseOffset: 3.7)
        for step in 0..<2_000 {
            let time = Double(step) * 43.2
            let camera = rig.camera(at: time, framing: framing, aspect: 1.6)
            let anchor = projectedAnchor(camera, aspect: 1.6)
            // Only the wander (±0.05 / ±0.04) separates them.
            #expect(simd_distance(anchor, framing) < 0.066, "t=\(time): anchor at \(anchor)")
            if simd_distance(anchor, framing) >= 0.066 { return }
        }
    }

    @Test func framingPushIsBoundedAndSmooth() {
        let rig = AutonomousCameraRig()
        var previous = rig.camera(at: 0, framing: SIMD2(-0.16, 0.03))
        var largestStep: Float = 0
        var pushed = 0
        for frame in 1...36_000 {    // 20 minutes at 30 FPS
            let camera = rig.camera(at: Double(frame) / 30, framing: SIMD2(-0.16, 0.03))
            largestStep = max(largestStep, simd_distance(previous.position, camera.position),
                              simd_distance(previous.target, camera.target))
            previous = camera
            let distance = simd_length(camera.position)
            #expect(distance <= 6.0 + 1e-4)
            if distance > 5.5 + 1e-3 { pushed += 1 }   // beyond the orbit's own maximum
        }
        #expect(largestStep < 0.02, "largest per-frame step \(largestStep)")
        #expect(pushed > 0, "the framing push should act at some point in 20 minutes")
    }

    @Test func orbitLingersAndSweeps() {
        // Azimuth rate ranges ~0.0135…0.0765 rad/s: measure via the camera.
        let rig = AutonomousCameraRig()
        var slowest = Double.infinity, fastest = 0.0
        for step in 0..<1_400 {
            let time = Double(step)
            let a = rig.camera(at: time).position, b = rig.camera(at: time + 1).position
            let rate = Double(abs(atan2(b.x, b.z) - atan2(a.x, a.z)))
            guard rate < 1 else { continue }      // skip the ±π wrap
            slowest = min(slowest, rate); fastest = max(fastest, rate)
        }
        #expect(slowest < 0.02)
        #expect(fastest > 0.06)
    }

    // MARK: Wide passages (milestone 2.7)

    @Test func lensOpensSlowlyForWidePassages() {
        let rig = AutonomousCameraRig(phaseOffset: 3.7)
        let base = AutonomousCameraRig.baseFieldOfView
        var previous = rig.fieldOfView(at: 0)
        var wide = 0, samples = 0, fastest: Float = 0
        for step in 1...20_000 {                   // ~5.5 hours, 1 s apart
            let fieldOfView = rig.fieldOfView(at: Double(step))
            #expect(fieldOfView >= base - 1e-6 && fieldOfView <= base + 0.32 + 1e-6)
            fastest = max(fastest, abs(fieldOfView - previous))
            previous = fieldOfView
            samples += 1
            if fieldOfView > base + 0.16 { wide += 1 }
        }
        #expect(fastest < 0.0021, "lens changed \(fastest) rad in one second")
        // Wide passages are a minority of the time, but they do happen.
        let share = Double(wide) / Double(samples)
        #expect(share > 0.1 && share < 0.4, "wide share \(share)")
        // The camera carries the lens to the renderer.
        #expect(rig.camera(at: 500).verticalFieldOfView == rig.fieldOfView(at: 500))
    }
}

