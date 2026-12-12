import CoreMotion
import UIKit
import simd

/// 3-DoF head rotation from CoreMotion, used **only while ARKit is off** (VR headset, fully immersive 360°
/// worlds). While ARKit runs, the head pose is ARKit's `camera.transform` alone — ARKit already fuses the
/// gyroscope, so no CoreMotion rotation is ever applied on top of it.
///
/// One conversion, no hand-written conjugation or convention guessing:
///
///     orientation = yaw · Rx(−90°) · q · Rz(θ_interface)
///
///  • `q` — `CMAttitude.quaternion` in the `.xArbitraryZVertical` reference frame (device → reference, Z up).
///  • `Rx(−90°)` — reference (Z up) → RealityKit world (Y up, −Z forward): ref +Z → world +Y, ref +Y → world −Z.
///  • `Rz(θ)` — RealityKit camera axes → device axes for the current interface orientation, so the camera's +Y
///    is the screen's up: portrait 0°, landscape-right −90°, landscape-left +90°, upside-down 180°.
///  • `yaw` — a rotation about world +Y only: aligns CoreMotion's arbitrary heading with the ARKit heading at
///    hand-off, and is what `recenter()` adjusts (pitch and roll are never touched).
///
/// Checked cases (q maps device axes to reference axes):
///  • Portrait, phone upright, back camera level: q sends device +Y → ref +Z; Rz(0) keeps camera +Y = device +Y;
///    Rx(−90°) sends ref +Z → world +Y ⇒ camera +Y = world +Y. Forward −Z = device −Z (out of the back) is
///    horizontal in the reference frame, so it stays horizontal in the world.
///  • Landscape-right, phone upright (top edge to the left): device +X points up, q sends it → ref +Z;
///    Rz(−90°) sends camera +Y → device +X ⇒ camera +Y = world +Y; camera +X → device −Y = screen right.
///  • Yaw about world +Y by `a` turns the forward heading by exactly `a` and leaves the pitch (forward·Y) as is.
///
/// The result is directly the render camera's orientation (`pose`); no further turn is needed for display.
/// Sampled by polling `deviceMotion` from the 120 Hz display tick (`update(interface:)`), so the newest
/// sensor-fused attitude is used every frame with no queue hop and no smoothing lag.
@MainActor
final class MotionHeadTracker {
    /// One motion manager for the whole app (Apple: create a single instance).
    private static let manager = CMMotionManager()
    /// CoreMotion's fastest device-motion rate; the display tick reads the newest sample at 120 Hz.
    static let updateInterval: TimeInterval = 1.0 / 100.0

    /// Reference frame (Z up) → RealityKit world (Y up).
    private static let referenceToWorld = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(1, 0, 0))
    private static let worldUp = SIMD3<Float>(0, 1, 0)

    private(set) var isRunning = false
    /// Render-camera pose (RealityKit convention, +Y = screen up for the current interface orientation).
    private(set) var pose = matrix_identity_float4x4
    private var position = SIMD3<Float>.zero
    /// Heading (radians about world +Y) the view was facing at hand-off; `recenter()` returns to it.
    private var referenceHeading: Float = 0
    /// Rotation about world +Y applied in front of the converted attitude.
    private var yaw = simd_quatf(angle: 0, axis: MotionHeadTracker.worldUp)
    /// The yaw has been set from the first valid sample after `start(from:)`.
    private var aligned = false

    /// Starts CoreMotion and continues from `transform` (ARKit's camera pose when ARKit is paused, or the last
    /// gyro pose when returning to the foreground): same position, same heading.
    func start(from transform: simd_float4x4) {
        position = transform.translation
        referenceHeading = Self.heading(of: simd_normalize(simd_quatf(transform)))
        yaw = simd_quatf(angle: 0, axis: Self.worldUp)
        aligned = false
        // Until the first sample arrives: level, facing the hand-off heading.
        pose = simd_float4x4(translation: position, rotation: simd_quatf(angle: referenceHeading, axis: Self.worldUp))
        guard !isRunning else { return }
        let manager = Self.manager
        guard manager.isDeviceMotionAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryZVertical) else { return }
        manager.deviceMotionUpdateInterval = Self.updateInterval
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        Self.manager.stopDeviceMotionUpdates()
        isRunning = false
        aligned = false
    }

    /// Reads the newest attitude and converts it for `interface` (read live every frame, so the pose is right
    /// even while a rotation to landscape is still being applied).
    func update(interface: UIInterfaceOrientation) {
        guard isRunning, let motion = Self.manager.deviceMotion else { return }
        let q = motion.attitude.quaternion
        let attitude = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        guard Self.isValid(attitude) else { return }
        let device = simd_normalize(Self.referenceToWorld * simd_normalize(attitude) * Self.cameraToDevice(interface))
        if !aligned {
            yaw = simd_quatf(angle: referenceHeading - Self.heading(of: device), axis: Self.worldUp)
            aligned = true
        }
        pose = simd_float4x4(translation: position, rotation: simd_normalize(yaw * device))
    }

    /// Yaw-only recenter: the current heading becomes the hand-off heading (where the windows were laid out).
    /// Pitch and roll are untouched.
    func recenter() {
        guard aligned else { return }
        let current = simd_normalize(simd_quatf(pose))
        let correction = simd_quatf(angle: referenceHeading - Self.heading(of: current), axis: Self.worldUp)
        yaw = simd_normalize(correction * yaw)
        pose = simd_float4x4(translation: position, rotation: simd_normalize(correction * current))
    }

    // MARK: Conversion helpers

    /// RealityKit camera axes → CoreMotion device axes for an interface orientation (rotation about the screen
    /// normal, device +Z). Landscape-right: screen-up = device +X, screen-right = device −Y.
    private static func cameraToDevice(_ interface: UIInterfaceOrientation) -> simd_quatf {
        let angle: Float
        switch interface {
        case .landscapeRight: angle = -.pi / 2
        case .landscapeLeft: angle = .pi / 2
        case .portraitUpsideDown: angle = .pi
        default: angle = 0
        }
        return simd_quatf(angle: angle, axis: SIMD3<Float>(0, 0, 1))
    }

    private static func isValid(_ q: simd_quatf) -> Bool {
        let v = q.vector
        guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else { return false }
        let length = simd_length(v)
        return length > 0.9 && length < 1.1
    }

    /// Heading (radians about world +Y) of a camera's forward (−Z) axis; 0 = looking along −Z. A rotation of
    /// `a` about +Y changes it by exactly `a`, independent of the camera's roll.
    private static func heading(of orientation: simd_quatf) -> Float {
        let f = orientation.act(SIMD3<Float>(0, 0, -1))
        guard simd_length(SIMD2<Float>(f.x, f.z)) > 1e-3 else {
            // Looking straight down (up): the camera's up (down) axis points along the horizontal heading.
            let u = orientation.act(SIMD3<Float>(0, 1, 0)) * (f.y < 0 ? 1 : -1)
            return atan2(-u.x, -u.z)
        }
        return atan2(-f.x, -f.z)
    }
}
