import CoreMotion
import simd

/// 3-DoF head tracking from the gyroscope. Used while the camera / LiDAR / ARKit are paused to save power
/// (VR headset mode, fully immersive 360° worlds): orientation continues from the last ARKit pose.
///
/// The rotation since start is taken in the *device* frame (`q₀⁻¹ · q`, CoreMotion attitude = device → world)
/// and re-expressed in ARKit's camera frame, so it does not depend on CoreMotion's arbitrary X heading: a pure
/// yaw stays a yaw and a pure look-down stays a pitch.
@MainActor
final class MotionHeadTracker {
    /// ARKit camera axes in CoreMotion device axes: x_cam = −y_dev (toward the Home / bottom edge),
    /// y_cam = +x_dev, z_cam = +z_dev — a −90° turn about the screen normal.
    private static let cameraToDevice = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(0, 0, 1))

    private let manager = CMMotionManager()
    /// Raw attitude at start (converted with `toDeviceToWorld` at use time).
    private var baseMotion: simd_quatf?
    /// Attitude convention, verified against gravity (which is unambiguously in the device frame):
    /// true = quaternion maps device → world, false = world → device, nil = not yet decided (assume true).
    private var attitudeIsDeviceToWorld: Bool?
    private var baseAR = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var position = SIMD3<Float>.zero
    private(set) var isRunning = false
    private(set) var pose = matrix_identity_float4x4

    /// Starts from the ARKit camera transform at the moment ARKit is paused.
    func start(from arTransform: simd_float4x4) {
        guard !isRunning else { return }
        baseMotion = nil
        baseAR = simd_quatf(arTransform)
        position = arTransform.translation
        pose = arTransform
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 100.0
        isRunning = true
        // Magnetometer-corrected heading when available: no slow yaw drift during long sessions.
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let reference: CMAttitudeReferenceFrame = frames.contains(.xArbitraryCorrectedZVertical)
            ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
        manager.startDeviceMotionUpdates(using: reference, to: .main) { @Sendable [weak self] motion, _ in
            guard let motion else { return }
            let q = motion.attitude.quaternion
            let gx = motion.gravity.x, gy = motion.gravity.y, gz = motion.gravity.z
            Task { @MainActor in self?.update(q, gravity: SIMD3<Float>(Float(gx), Float(gy), Float(gz))) }
        }
    }

    func stop() {
        guard isRunning else { return }
        manager.stopDeviceMotionUpdates()
        isRunning = false
    }

    private func update(_ q: CMQuaternion, gravity: SIMD3<Float>) {
        guard isRunning else { return }
        let raw = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        latchConvention(raw: raw, gravity: gravity)
        let rawBase = baseMotion ?? raw
        baseMotion = rawBase
        let current = toDeviceToWorld(raw)
        let base = toDeviceToWorld(rawBase)
        // Device-frame rotation since start, conjugated into the camera frame, applied to the start pose.
        let deltaDevice = base.inverse * current
        let deltaCamera = Self.cameraToDevice.inverse * deltaDevice * Self.cameraToDevice
        let orientation = simd_normalize(baseAR * deltaCamera)
        pose = simd_float4x4(translation: position, rotation: orientation)
    }

    private func toDeviceToWorld(_ raw: simd_quatf) -> simd_quatf {
        (attitudeIsDeviceToWorld ?? true) ? raw : raw.inverse
    }

    /// World "down" (−Z in CoreMotion's reference frame) expressed in the device frame must equal the measured
    /// gravity direction. Whichever reading of the quaternion reproduces it is the right one; decided once the
    /// two readings disagree clearly (near-degenerate poses never decide it).
    private func latchConvention(raw: simd_quatf, gravity: SIMD3<Float>) {
        guard attitudeIsDeviceToWorld == nil, simd_length(gravity) > 0.5 else { return }
        let g = simd_normalize(gravity)
        let down = SIMD3<Float>(0, 0, -1)
        let asDeviceToWorld = simd_dot(raw.inverse.act(down), g)
        let asWorldToDevice = simd_dot(raw.act(down), g)
        if asDeviceToWorld - asWorldToDevice > 0.5 {
            attitudeIsDeviceToWorld = true
        } else if asWorldToDevice - asDeviceToWorld > 0.5 {
            attitudeIsDeviceToWorld = false
        }
    }
}
