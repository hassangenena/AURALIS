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
}
