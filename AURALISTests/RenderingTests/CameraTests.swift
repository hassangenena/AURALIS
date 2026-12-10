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
        // The bounding sphere of the organism has radius 3; the camera must stay outside it.
        #expect(distance > 3.5 && distance < 7)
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
}
