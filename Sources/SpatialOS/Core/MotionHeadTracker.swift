import CoreMotion
import simd

/// 3-DoF head tracking from the gyroscope. Used while the camera / LiDAR / ARKit are paused to save
/// power (fully immersive VR or 360° world): orientation continues from the last ARKit pose.
@MainActor
final class MotionHeadTracker {
    private let manager = CMMotionManager()
    private var baseMotion: simd_quatf?
    private var baseAR = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var position = SIMD3<Float>.zero
    private(set) var isRunning = false
    private(set) var pose = matrix_identity_float4x4

    /// Starts from the ARKit camera transform at the moment ARKit is paused.
    func start(from arTransform: simd_float4x4) {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        baseMotion = nil
        baseAR = simd_quatf(arTransform)
        position = arTransform.translation
        pose = arTransform
        manager.deviceMotionUpdateInterval = 1.0 / 90.0
        isRunning = true
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { @Sendable [weak self] motion, _ in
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
        // Rotation since start, expressed in the (Z-up) motion world, then re-expressed in ARKit's Y-up world.
        let delta = current * base.inverse
        let v = delta.imag
        let deltaAR = simd_quatf(ix: v.x, iy: v.z, iz: -v.y, r: delta.real)
        let orientation = simd_normalize(deltaAR * baseAR)
        pose = simd_float4x4(translation: position, rotation: orientation)
    }
}
