import CoreMotion
import UIKit
import simd

/// 3-DoF head rotation from the gyroscope at 60 Hz, continuous with ARKit's camera pose.
///
/// Used three ways:
///  • ARKit paused (VR headset, fully immersive 360° worlds): the head pose comes from here alone;
///  • ARKit running but `.limited` / `.relocalizing`: rotation keeps following the head from here, starting at the
///    last good ARKit pose, so turning never freezes in dim light;
///  • the phone's own non-AR camera (`renderTransform`) is turned to the current interface orientation.
///
/// Conventions:
///  • CoreMotion's attitude quaternion maps device-frame vectors to the reference frame (device → world): with
///    the phone upright in portrait, pitch ≈ +90° and q rotates the device's +Y (top edge) onto world +Z (up),
///    while gravity in the device frame is q⁻¹·(0, 0, −1) = (0, −1, 0). No run-time guessing.
///  • The rotation since the anchor is taken in the device frame (`q₀⁻¹ · q`) and re-expressed in ARKit's camera
///    frame, so CoreMotion's arbitrary heading never matters: a pure yaw stays a yaw, a look-down stays a pitch.
///  • ARKit's camera frame is the sensor's landscape-right frame in every interface orientation; the pose is
///    kept in that frame (like `ARFrame.camera.transform`) and only `renderTransform` rotates it for display.
@MainActor
final class MotionHeadTracker {
    /// One motion manager for the whole app (Apple: create a single instance).
    private static let manager = CMMotionManager()
    static let updateInterval: TimeInterval = 1.0 / 60.0

    /// ARKit camera axes in CoreMotion device axes: x_cam = −y_dev (toward the Home / bottom edge),
    /// y_cam = +x_dev, z_cam = +z_dev — a −90° turn about the screen normal.
    private static let cameraToDevice = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(0, 0, 1))
    private static let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// Light SLERP toward each new sample (60 Hz): removes sensor jitter with ~10 ms of lag.
    private static let smoothing: Float = 0.6

    /// Device → world attitude at the anchor. Set only from a valid, stable sample (never from the first,
    /// possibly unsettled reading after start).
    private var baseMotion: simd_quatf?
    /// ARKit camera orientation / position the rotation continues from.
    private var baseAR = MotionHeadTracker.identity
    private var position = SIMD3<Float>.zero
    /// Yaw about world +Y applied after the gyro rotation (`recenter`).
    private var yawCorrection = MotionHeadTracker.identity
    private var latestMotion: simd_quatf?
    private var previousSample: simd_quatf?
    private var stableSamples = 0
    private var smoothed: simd_quatf?
    private(set) var isRunning = false
    /// Camera pose in ARKit's camera convention (continuous with `ARFrame.camera.transform`).
    private(set) var pose = matrix_identity_float4x4
    /// A valid gyro anchor exists, so `pose` follows the head.
    var isTracking: Bool { isRunning && baseMotion != nil }

    /// Starts the 60 Hz updates (idempotent). Corrected-Z-vertical reference: magnetometer-corrected heading, so
    /// no slow yaw drift during long sessions.
    func start() {
        guard !isRunning else { return }
        let manager = Self.manager
        guard manager.isDeviceMotionAvailable else { return }
        isRunning = true
        previousSample = nil
        stableSamples = 0
        manager.deviceMotionUpdateInterval = Self.updateInterval
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let reference: CMAttitudeReferenceFrame = frames.contains(.xArbitraryCorrectedZVertical)
            ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
        manager.startDeviceMotionUpdates(using: reference, to: .main) { @Sendable [weak self] motion, _ in
            guard let motion else { return }
            let q = motion.attitude.quaternion
            // Delivered on the main queue: handle it synchronously (no extra hop, no added latency).
            MainActor.assumeIsolated {
                self?.ingest(simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w)))
            }
        }
    }

    /// Starts (if needed) and continues from the ARKit camera transform at the moment ARKit is paused.
    func start(from arTransform: simd_float4x4) {
        start()
        rebase(to: arTransform)
    }

    func stop() {
        guard isRunning else { return }
        Self.manager.stopDeviceMotionUpdates()
        isRunning = false
        baseMotion = nil
        latestMotion = nil
        previousSample = nil
        stableSamples = 0
        smoothed = nil
    }

    /// Re-anchors the rotation to an ARKit camera transform (called every frame while ARKit tracks normally, so a
    /// tracking loss continues from the last good pose). Pairs it with the newest gyro sample once the gyro has
    /// produced a stable anchor; before that the anchor still waits for a stable reading.
    func rebase(to arTransform: simd_float4x4) {
        baseAR = simd_normalize(simd_quatf(arTransform))
        position = arTransform.translation
        yawCorrection = Self.identity
        if baseMotion != nil, let latest = latestMotion { baseMotion = latest }
        smoothed = baseAR
        pose = arTransform
    }

    /// Re-centres the view in front of the user: the current heading becomes the anchor's heading (pitch and
    /// roll untouched), so content that was straight ahead at the anchor is straight ahead again.
    func recenter() {
        guard let current = smoothed else { return }
        let unCorrected = yawCorrection.inverse * current
        let target = Self.heading(of: baseAR)
        let now = Self.heading(of: unCorrected)
        yawCorrection = simd_quatf(angle: target - now, axis: SIMD3<Float>(0, 1, 0))
        let orientation = simd_normalize(yawCorrection * unCorrected)
        smoothed = orientation
        pose = simd_float4x4(translation: position, rotation: orientation)
    }

    /// `pose` turned for a RealityKit camera entity rendering the given interface orientation (the camera's +Y
    /// must be the screen's up). Identity turn for landscape-right, the sensor's native orientation.
    func renderTransform(for interface: UIInterfaceOrientation) -> simd_float4x4 {
        Self.renderTransform(pose, for: interface)
    }

    /// Turns an ARKit-convention camera transform into one whose +Y is the screen's up for `interface`.
    ///  portrait:            x_screen = y_cam,  y_screen = −x_cam  → +90° about the view axis
    ///  landscape-left:      x_screen = −x_cam, y_screen = −y_cam  → 180°
    ///  portrait upside-down: x_screen = −y_cam, y_screen = x_cam  → −90°
    static func renderTransform(_ transform: simd_float4x4, for interface: UIInterfaceOrientation) -> simd_float4x4 {
        let angle: Float
        switch interface {
        case .portrait: angle = .pi / 2
        case .landscapeLeft: angle = .pi
        case .portraitUpsideDown: angle = -.pi / 2
        default: angle = 0
        }
        guard angle != 0 else { return transform }
        let rotation = simd_normalize(simd_quatf(transform) * simd_quatf(angle: angle, axis: SIMD3<Float>(0, 0, 1)))
        return simd_float4x4(translation: transform.translation, rotation: rotation)
    }

    // MARK: Samples

    private func ingest(_ raw: simd_quatf) {
        guard isRunning, Self.isValid(raw) else { return }
        let sample = simd_normalize(raw)
        latestMotion = sample
        guard let base = baseMotion else {
            // Anchor only on a stable reading: three consecutive samples, each < ~6° from the previous one
            // (rejects the unsettled first readings after start). Once anchored, every valid sample is used —
            // a fast head turn is never dropped.
            if let previous = previousSample, Self.angle(between: previous, and: sample) < 0.1 {
                stableSamples += 1
            } else {
                stableSamples = 0
            }
            previousSample = sample
            if stableSamples >= 2 {
                baseMotion = sample
                previousSample = nil
                stableSamples = 0
            }
            return
        }
        // Device-frame rotation since the anchor, conjugated into the camera frame, applied to the anchor pose.
        let deltaDevice = base.inverse * sample
        let deltaCamera = Self.cameraToDevice.inverse * deltaDevice * Self.cameraToDevice
        let target = simd_normalize(yawCorrection * baseAR * deltaCamera)
        let previous = smoothed ?? target
        // Shortest-path SLERP (q and −q are the same rotation): never a flip.
        let aligned = simd_dot(previous.vector, target.vector) < 0 ? simd_quatf(vector: -target.vector) : target
        let orientation = simd_normalize(simd_slerp(previous, aligned, Self.smoothing))
        smoothed = orientation
        pose = simd_float4x4(translation: position, rotation: orientation)
    }

    private static func isValid(_ q: simd_quatf) -> Bool {
        let v = q.vector
        guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else { return false }
        let length = simd_length(v)
        return length > 0.9 && length < 1.1
    }

    private static func angle(between a: simd_quatf, and b: simd_quatf) -> Float {
        let d = min(abs(simd_dot(a.vector, b.vector)), 1)
        return 2 * acos(d)
    }

    /// Heading (radians about world +Y) of a camera's forward (−Z) axis; 0 = looking along −Z.
    private static func heading(of orientation: simd_quatf) -> Float {
        let f = orientation.act(SIMD3<Float>(0, 0, -1))
        guard simd_length(SIMD2<Float>(f.x, f.z)) > 1e-3 else {
            // Looking straight up / down: use the camera's up axis projected to the floor instead.
            let u = orientation.act(SIMD3<Float>(0, 1, 0))
            return atan2(-u.x, -u.z)
        }
        return atan2(-f.x, -f.z)
    }
}
