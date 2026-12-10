import Foundation
import simd

/// Produces slow, non-repeating camera drift around the scene.
///
/// The camera orbits the origin on a sphere whose radius, height and azimuth
/// are driven by sums of sines with incommensurate frequencies. That gives
/// motion that never visibly loops but stays smooth and bounded, which is what
/// a wallpaper needs: the viewer should feel observed movement, not travel.
struct AutonomousCameraRig: Sendable {
    var baseDistance: Double = 5.2
    var phaseOffset: Double = 0

    func camera(at time: Double) -> CameraState {
        let t = time + phaseOffset
        // Frequencies chosen so their ratios are irrational-ish (no short period).
        let azimuth = 0.045 * t + 0.35 * sin(0.013 * t)
        let elevation = 0.18 * sin(0.021 * t + 1.3) + 0.06 * sin(0.057 * t)
        let distance = baseDistance + 0.45 * sin(0.017 * t + 0.4)

        let position = SIMD3<Float>(
            Float(distance * cos(elevation) * sin(azimuth)),
            Float(distance * sin(elevation)),
            Float(distance * cos(elevation) * cos(azimuth))
        )
        // Let the look-at point wander slightly so the subject is not pinned
        // to the exact centre of the frame.
        let target = SIMD3<Float>(
            Float(0.25 * sin(0.031 * t)),
            Float(0.15 * sin(0.023 * t + 2.0)),
            0
        )
        return CameraState(position: position, target: target)
    }
}

/// Orthonormal camera basis used to generate primary rays in the shader.
struct CameraBasis: Equatable, Sendable {
    var forward: SIMD3<Float>
    var right: SIMD3<Float>
    var up: SIMD3<Float>

    /// Builds a right-handed basis looking from `camera.position` toward
    /// `camera.target`. Falls back to a safe up vector when looking straight
    /// up or down, where `forward × up` would be degenerate.
    init(camera: CameraState) {
        var forward = camera.target - camera.position
        if simd_length_squared(forward) < 1e-8 { forward = SIMD3(0, 0, -1) }
        forward = simd_normalize(forward)

        var worldUp = camera.up
        if abs(simd_dot(forward, simd_normalize(worldUp))) > 0.999 {
            worldUp = SIMD3(0, 0, 1)
        }
        let right = simd_normalize(simd_cross(forward, worldUp))
        let up = simd_cross(right, forward)
        self.forward = forward
        self.right = right
        self.up = up
    }
}

/// Matrices for rasterised content. They must agree exactly with the
/// raymarcher's ray generation (`forward + x·aspect·tan·right + y·tan·up`),
/// otherwise particles would drift relative to the organism.
enum CameraMath {
    /// Right-handed view matrix: camera at origin looking down −Z.
    static func viewMatrix(position: SIMD3<Float>, basis: CameraBasis) -> simd_float4x4 {
        let r = basis.right, u = basis.up, f = basis.forward
        return simd_float4x4(columns: (
            SIMD4(r.x, u.x, -f.x, 0),
            SIMD4(r.y, u.y, -f.y, 0),
            SIMD4(r.z, u.z, -f.z, 0),
            SIMD4(-simd_dot(r, position), -simd_dot(u, position), simd_dot(f, position), 1)
        ))
    }

    /// Right-handed perspective projection with Metal's [0, 1] clip depth.
    static func perspective(tanHalfFov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let ys = 1 / tanHalfFov
        let xs = ys / aspect
        let zs = far / (near - far)
        return simd_float4x4(columns: (
            SIMD4(xs, 0, 0, 0),
            SIMD4(0, ys, 0, 0),
            SIMD4(0, 0, zs, -1),
            SIMD4(0, 0, zs * near, 0)
        ))
    }
}
