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
    private var baseMotion: simd_quatf?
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
            guard let q = motion?.attitude.quaternion else { return }
            Task { @MainActor in self?.update(q) }
        }
    }

    func stop() {
        guard isRunning else { return }
        manager.stopDeviceMotionUpdates()
        isRunning = false
    }

    private func update(_ q: CMQuaternion) {
        guard isRunning else { return }
        let current = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        let base = baseMotion ?? current
        baseMotion = base
        // Device-frame rotation since start, conjugated into the camera frame, applied to the start pose.
        let deltaDevice = base.inverse * current
        let deltaCamera = Self.cameraToDevice.inverse * deltaDevice * Self.cameraToDevice
        let orientation = simd_normalize(baseAR * deltaCamera)
        pose = simd_float4x4(translation: position, rotation: orientation)
    }
}
