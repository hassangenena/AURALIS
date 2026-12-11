import Foundation
import simd

/// Produces slow, non-repeating camera drift around the scene.
///
/// The camera orbits the origin on a sphere whose radius, height and azimuth
/// are driven by sums of sines with incommensurate frequencies. That gives
/// motion that never visibly loops but stays smooth and bounded, which is what
/// a wallpaper needs: the viewer should feel observed movement, not travel.
///
/// Composition (milestone 2.6, TD-016): instead of looking at the origin, the
/// camera aims so the anchor lands at a chosen screen position (`framing`,
/// from CompositionLayout), with a slow wander around it. The orbit speed
/// also swells and ebbs over ~12 minutes, so there are long, nearly still
/// "lingering" passages between slow sweeps.
struct AutonomousCameraRig: Sendable {
    /// 5.3 ± 0.2, plus up to 0.5 framing push: 5.1…6.0 units.
    var baseDistance: Double = 5.3
    var phaseOffset: Double = 0

    /// Camera at `time`, framing the anchor at `framing` (NDC, x right, y up)
    /// on a screen of width / height `aspect`.
    func camera(at time: Double, framing: SIMD2<Float> = .zero, aspect: Float = 1.6) -> CameraState {
        let t = time + phaseOffset
        // Frequencies chosen so their ratios are irrational-ish (no short period).
        // Azimuth rate = 0.045 + 0.0315·cos(0.009 t): between 0.0135 rad/s
        // (lingering) and 0.0765 rad/s (a slow sweep).
        let azimuth = 0.045 * t + 3.5 * sin(0.009 * t)
        let elevation = 0.18 * sin(0.021 * t + 1.3) + 0.06 * sin(0.057 * t)
        let orbitDistance = baseDistance + 0.2 * sin(0.017 * t + 0.4)
        let direction = SIMD3<Float>(Float(cos(elevation) * sin(azimuth)),
                                     Float(sin(elevation)),
                                     Float(cos(elevation) * cos(azimuth)))
        // Keep the subject from overfilling the frame: when its lobes spread
        // across the view, or one swings toward the lens (perspective blows it
        // up), the camera eases back. At most maxFramingPush, keeping the
        // orbit within 6.0 units (WorldGenerator keeps every middle-layer
        // structure's bounds beyond 6.15).
        let distance = orbitDistance + framingPush(cameraDirection: direction, distance: orbitDistance, time: time)

        let position = direction * Float(distance)

        // Where the anchor should appear: the framing point plus a slow wander,
        // so the subject is never pinned to one spot of the frame.
        let wander = SIMD2<Float>(Float(0.05 * sin(0.031 * t)), Float(0.04 * sin(0.023 * t + 2.0)))
        let screen = framing + wander

        // Aim so the origin projects to `screen`: shift the look-at point
        // against the desired offset, measured at the anchor's depth. That is
        // exact only for small offsets, so two corrections against the
        // measured projection remove the remaining error (< 0.001 NDC).
        let fieldOfView = fieldOfView(at: time)
        let tanHalfFov = tan(fieldOfView * 0.5)
        let toAnchor = CameraBasis(camera: CameraState(position: position, target: .zero))
        let depth = simd_length(position)
        func aim(_ offset: SIMD2<Float>) -> SIMD3<Float> {
            -toAnchor.right * (offset.x * depth * aspect * tanHalfFov) - toAnchor.up * (offset.y * depth * tanHalfFov)
        }
        var offset = screen
        var target = aim(offset)
        for _ in 0..<2 {
            let basis = CameraBasis(camera: CameraState(position: position, target: target))
            let local = -position                                       // anchor relative to the camera
            let ahead = simd_dot(local, basis.forward)
            guard ahead > 0.1 else { break }
            let projected = SIMD2(simd_dot(local, basis.right) / (ahead * aspect * tanHalfFov),
                                  simd_dot(local, basis.up) / (ahead * tanHalfFov))
            offset += screen - projected
            target = aim(offset)
        }
        return CameraState(position: position, target: target, verticalFieldOfView: fieldOfView)
    }

    /// Lens at rest (vertical field of view, radians).
    static let baseFieldOfView: Float = CameraState().verticalFieldOfView
    /// How much wider the lens gets at the height of a wide passage.
    static let widePassageWidening: Float = 0.32

    /// Vertical field of view at `time` (milestone 2.7). Most of the time the
    /// lens rests at `baseFieldOfView`, a close portrait of the anchor. About
    /// every 17 minutes it slowly opens by up to 0.32 rad for several minutes:
    /// the anchor shrinks and the layered world behind it (TD-013) comes into
    /// view. The change rate stays below 0.002 rad/s, too slow to read as a zoom.
    func fieldOfView(at time: Double) -> Float {
        let t = time + phaseOffset
        let swell = max(0, sin(0.0061 * t + 0.9))
        return Self.baseFieldOfView + Self.widePassageWidening * Float(swell * swell)
    }

    /// The subject may extend at most this fraction of the frame's
    /// half-height from its centre (0.62 ≈ the body filling ~60% of the height).
    static let maxSubjectExtent: Float = 0.62
    /// The most the camera backs off to keep within that.
    static let maxFramingPush: Float = 0.5
    /// Margin for the domain warp and smooth union, which grow the surface
    /// beyond the lobe spheres by up to ~0.6 units.
    static let surfaceMargin: Float = 0.6

    /// Extra distance that keeps every part of the anchor (core and lobes,
    /// on the anchor's own clock: world time, as its seed is 0, TD-013)
    /// within `maxSubjectExtent` of the frame. For each sphere, the needed
    /// camera distance is depth-along-view + lateral extent / (tan · limit).
    /// Smooth (soft knee), so the dolly never jerks.
    /// Measured against the RESTING lens, so wide passages (wider lens) make
    /// the subject smaller instead of pulling the camera in.
    func framingPush(cameraDirection: SIMD3<Float>, distance: Double, time: Double) -> Double {
        let tanHalfFov = tan(Self.baseFieldOfView * 0.5)
        let toCamera = simd_normalize(cameraDirection)
        var spheres = [SIMD4<Float>(0, 0, 0, 1.05)]                       // core
        spheres += FrameRenderer.organismLobes(time: time, spread: 1)
        var needed: Float = 0
        for sphere in spheres {
            let centre = SIMD3(sphere.x, sphere.y, sphere.z)
            let towardCamera = simd_dot(centre, toCamera)                  // closer to the lens: > 0
            let lateral = simd_length(centre - towardCamera * toCamera) + sphere.w + Self.surfaceMargin
            needed = max(needed, towardCamera + lateral / (tanHalfFov * Self.maxSubjectExtent))
        }
        let shortfall = needed - Float(distance)
        let soft = 0.5 * (shortfall + (shortfall * shortfall + 0.04).squareRoot())   // smooth max(0, ·)
        return Double(min(soft, Self.maxFramingPush))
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
