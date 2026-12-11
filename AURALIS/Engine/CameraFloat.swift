import Foundation
import simd

/// A gentle, music-driven float of the camera position (milestone 4.2).
///
/// Three sines on incommensurate periods (about 3.5–6 s) trace a slow,
/// never-repeating figure; the camera keeps aiming at its target, so the
/// view sways slightly around the subject and the composition holds. The
/// amplitude comes from the BehaviorEngine's envelope, so the float fades
/// in and out over seconds. It runs on the camera clock (`cameraTime`),
/// which only advances while the world does.
enum CameraFloat {
    /// World units at full amplitude: about 1.5° of view change at the
    /// camera's usual distance (~5 units). Small on purpose.
    static let maximumOffset: Float = 0.13

    static func offset(amplitude: Float, time: Double) -> SIMD3<Float> {
        guard amplitude > 0 else { return .zero }
        let x = sin(2 * Double.pi * time / 5.3)
        let y = sin(2 * Double.pi * time / 3.7 + 1.1) * 0.7
        let z = sin(2 * Double.pi * time / 6.1 + 2.3) * 0.5
        return SIMD3<Float>(Float(x), Float(y), Float(z)) * (min(amplitude, 1) * maximumOffset)
    }
}
