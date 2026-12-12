@preconcurrency import ARKit
import Foundation
import CoreImage
import ImageIO
import Observation
import RealityKit
import UIKit

/// A gaze ray derived from ARKit user-face tracking (front TrueDepth camera running
/// alongside the world-tracking back camera).
struct GazeSample: Sendable {
    var ray: Ray
    var timestamp: TimeInterval
}

/// Owns the ARSession and everything ARKit-related: LiDAR scene reconstruction,
/// environment probes, light estimation, user face gaze and world-map persistence.
@MainActor
@Observable
final class ARSessionController: NSObject, ARSessionDelegate {
    // MARK: Observable status (changes rarely)
    private(set) var trackingText = "Starting…"
    private(set) var mappingText = "—"
    private(set) var lidarActive = false
    private(set) var faceGazeActive = false
    private(set) var hasSavedMap = false
    private(set) var statusMessage: String?
    private(set) var isRelocalized = true

    // MARK: Per-frame data (not observed)
    @ObservationIgnored private(set) var session = ARSession()
    @ObservationIgnored private(set) var cameraTransform = matrix_identity_float4x4
    @ObservationIgnored private(set) var ambientIntensity: Float = 1000
    @ObservationIgnored private(set) var colorTemperature: Float = 6500
    @ObservationIgnored private(set) var gazeSample: GazeSample?
    @ObservationIgnored private(set) var trackingNormal = false
    @ObservationIgnored private var lastCaptured: CVPixelBuffer?
    /// True once ARKit has reached normal tracking at least once (used by the tracking-loss freeze).
    @ObservationIgnored private(set) var hasHadNormalTracking = false
    @ObservationIgnored private(set) var reconstructionOn = true
    @ObservationIgnored private var reconstructionStateTime: TimeInterval = 0
    @ObservationIgnored private var reconstructionAnchorPosition = SIMD3<Float>.zero
    @ObservationIgnored private var reconstructionBurstUntil: TimeInterval = 0
    /// Window anchors (identifier → latest transform) after ARKit refined them.
    @ObservationIgnored var onWindowAnchorsUpdated: (@MainActor ([UUID: simd_float4x4]) -> Void)?
    @ObservationIgnored private var mappingStatus: ARFrame.WorldMappingStatus = .notAvailable
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingRestore = false
    @ObservationIgnored private var relocalizeTask: Task<Void, Never>?
    /// The session was asked to run (false after `pause()`); used by the camera watchdog.
    @ObservationIgnored private(set) var isRunning = false
    /// Uptime of the newest camera frame (or of the last `run`, so a fresh start gets a grace period).
    @ObservationIgnored private(set) var lastFrameUptime: TimeInterval = 0
    /// Watchdog patience: 3 s, doubling after every re-run that still produced no frame (a slow cold start is
    /// never restarted in a loop), back to 3 s as soon as a frame arrives.
    @ObservationIgnored private var watchdogTimeout: TimeInterval = 3
    /// Face gaze (front camera), person segmentation and the LiDAR mesh are added only once the back camera is
    /// live: every (re)start runs a lean world-tracking configuration first so the room is on screen at once.
    @ObservationIgnored private var fullFeatures = false
    /// Uptime of the first frame after the latest (re)start; nil until the camera delivers.
    @ObservationIgnored private var firstFrameUptime: TimeInterval?
    /// Session failures since launch: 1+ → no front-camera face gaze, 2+ → lean configuration only.
    @ObservationIgnored private var failureCount = 0
    /// Uptime when the full configuration was last switched on (a stall right after it counts as a failure).
    @ObservationIgnored private var fullFeaturesUptime: TimeInterval = 0
    /// Saved-map decision that arrived before the camera was live (applied when it is).
    @ObservationIgnored private var deferredMap: (map: ARWorldMap?, exists: Bool, hadData: Bool)?
    /// ARKit reported that camera access is denied.
    private(set) var cameraDenied = false
    /// Camera format in use, e.g. "1920×1440 @ 60 fps" (shown by the status dot).
    private(set) var videoFormatText = "—"

    /// Called on every frame on the main actor (hand tracking input etc.).
    @ObservationIgnored var onFrame: (@MainActor (ARFrame) -> Void)?
    /// Called on the first camera frame after every (re)start.
    @ObservationIgnored var onCameraLive: (@MainActor () -> Void)?
    /// Called once tracking becomes normal after a (re)start so persisted windows can be restored.
    @ObservationIgnored var onReadyToRestoreLayout: (@MainActor () -> Void)?
    /// ARKit lost the camera to another capture client (or the system). See `AppModel.cameraInterrupted`.
    @ObservationIgnored var onInterrupted: (@MainActor () -> Void)?

    var enableFaceGaze = true

    func attach(to arView: ARView) {
        session = arView.session
        session.delegate = self
        session.delegateQueue = .main
        lidarActive = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    // MARK: Session lifecycle

    /// Starts (or resumes) the back camera immediately with a lean world-tracking configuration — the live
    /// room is on screen within the first frames; face gaze, segmentation and the LiDAR mesh follow ~1 s later.
    /// With `restoringSavedMap` the saved ARWorldMap is read and unarchived off the main actor meanwhile and,
    /// if one exists, the session is re-run with it to relocalize once the camera is live.
    func start(restoringSavedMap: Bool) {
        relocalizeTask?.cancel()
        relocalizeTask = nil
        deferredMap = nil
        cameraDenied = false
        isRunning = true
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        isRelocalized = true
        fullFeatures = false
        firstFrameUptime = nil
        session.run(makeConfiguration(initialMap: nil), options: [])
        startAutosave()
        guard restoringSavedMap else {
            pendingRestore = true
            return
        }
        // Layout restore waits for the map decision so windows are never placed in the wrong frame.
        pendingRestore = false
        relocalizeTask = Task { [weak self] in
            let data = await WorldMapStore.shared.loadMap()
            let exists = await WorldMapStore.shared.hasMap()
            var box: UncheckedBox<ARWorldMap>?
            if let data {
                box = await Task.detached(priority: .userInitiated) { () -> UncheckedBox<ARWorldMap>? in
                    guard let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
                        return nil
                    }
                    return UncheckedBox(map)
                }.value
            }
            guard let self, !Task.isCancelled, self.isRunning else { return }
            if self.fullFeatures {
                self.applyLoadedMap(box?.value, fileExists: exists, hadData: data != nil)
            } else {
                self.deferredMap = (box?.value, exists, data != nil)
            }
        }
    }

    /// The camera has been live for a moment: switch to the full configuration (and relocalize into the
    /// saved room if its map is ready).
    private func enableFullFeatures() {
        fullFeatures = true
        fullFeaturesUptime = ProcessInfo.processInfo.systemUptime
        if let pending = deferredMap {
            deferredMap = nil
            applyLoadedMap(pending.map, fileExists: pending.exists, hadData: pending.hadData)
        } else if failureCount < 2 {
            session.run(makeConfiguration(initialMap: nil), options: [])
        }
    }

    private func applyLoadedMap(_ map: ARWorldMap?, fileExists: Bool, hadData: Bool) {
        hasSavedMap = fileExists
        pendingRestore = true
        guard let map else {
            if hadData { statusMessage = "Saved room map could not be read; starting fresh." }
            return
        }
        isRelocalized = false
        session.run(makeConfiguration(initialMap: map), options: [.resetTracking, .removeExistingAnchors])
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        statusMessage = "Look around to relocalize your saved room…"
    }

    func pause() {
        relocalizeTask?.cancel()
        relocalizeTask = nil
        deferredMap = nil
        autosaveTask?.cancel()
        isRunning = false
        session.pause()
    }

    /// Camera watchdog: the session should be running but no frame arrived for a while (interrupted
    /// camera, a resume that never delivered) — run the configuration again, with growing patience.
    func restartIfStalled(now: TimeInterval) -> Bool {
        guard isRunning, now - lastFrameUptime > watchdogTimeout else { return false }
        // The camera went silent right after the extras were switched on: treat it like a session failure so
        // the next upgrade drops the front camera (then everything) instead of stalling the same way again.
        if fullFeatures, lastFrameUptime - fullFeaturesUptime < 6 { failureCount += 1 }
        lastFrameUptime = now
        watchdogTimeout = min(watchdogTimeout * 2, 24)
        // Back to the lean configuration: the camera first, the extras once it streams again.
        fullFeatures = false
        firstFrameUptime = nil
        session.run(makeConfiguration(initialMap: nil), options: [])
        return true
    }

    /// App returned to the foreground: if the camera has not delivered for a second, run it again now
    /// instead of waiting for the watchdog.
    func resumeAfterForeground(now: TimeInterval) {
        guard isRunning, now - lastFrameUptime > 1 else { return }
        lastFrameUptime = now
        watchdogTimeout = 3
        fullFeatures = false
        firstFrameUptime = nil
        session.run(makeConfiguration(initialMap: nil), options: [])
    }

    func resetSpace() async {
        relocalizeTask?.cancel()
        relocalizeTask = nil
        deferredMap = nil
        await WorldMapStore.shared.clear()
        hasSavedMap = false
        pendingRestore = false
        isRunning = true
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        session.run(makeConfiguration(initialMap: nil), options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
        statusMessage = "Space reset."
    }

    /// Highest-resolution 60 fps back-camera format (iPhone 16 Pro Max: 1920×1440 @ 60). Chosen the same way
    /// for every re-run so reconstruction toggles never switch formats (which would restart the camera).
    private static let preferredVideoFormat: ARConfiguration.VideoFormat? = {
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats.filter {
            $0.captureDevicePosition == .back && $0.framesPerSecond >= 60
        }
        return formats.max { a, b in
            a.imageResolution.width * a.imageResolution.height < b.imageResolution.width * b.imageResolution.height
        }
    }()

    private func makeConfiguration(initialMap: ARWorldMap?) -> ARWorldTrackingConfiguration {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.isLightEstimationEnabled = true
        config.environmentTexturing = .automatic
        if let format = Self.preferredVideoFormat {
            config.videoFormat = format
        }
        let format = config.videoFormat
        let text = "\(Int(format.imageResolution.width))×\(Int(format.imageResolution.height)) @ \(format.framesPerSecond) fps"
        if text != videoFormatText { videoFormatText = text }
        config.initialWorldMap = initialMap
        // Lean start: plain world tracking until the camera streams (and for good after two failures).
        guard fullFeatures, failureCount < 2 else { return config }
        if reconstructionOn, ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        // Occlusion comes from the LiDAR mesh (RealityKit `.occlusion`); the per-frame `.sceneDepth` map is
        // not read anywhere, so it is not requested (saves a 60 Hz depth pipeline).
        // The front camera is the first thing dropped if the session ever fails.
        if enableFaceGaze, failureCount == 0, ARWorldTrackingConfiguration.supportsUserFaceTracking {
            config.userFaceTrackingEnabled = true
        }
        // Hands / people stay in front of virtual content and feed the VR person overlay.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation) {
            config.frameSemantics.insert(.personSegmentation)
        }
        return config
    }

    // MARK: World map persistence

    /// Captures the current world map and writes it to disk. Returns true on success.
    @discardableResult
    func saveWorldMap() async -> Bool {
        guard mappingStatus == .mapped || mappingStatus == .extending else {
            statusMessage = "Scan more of the room before saving (mapping: \(mappingText))."
            return false
        }
        do {
            let map = try await session.currentWorldMap()
            let box = UncheckedBox(map)
            let data = try await Task.detached(priority: .utility) {
                try NSKeyedArchiver.archivedData(withRootObject: box.value, requiringSecureCoding: true)
            }.value
            try await WorldMapStore.shared.saveMap(data)
            hasSavedMap = true
            statusMessage = "Room saved (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))."
            return true
        } catch {
            statusMessage = "Could not save room: \(error.localizedDescription)"
            return false
        }
    }

    private func startAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard let self, !Task.isCancelled else { return }
                if self.mappingStatus == .mapped && self.trackingNormal {
                    await self.saveWorldMap()
                }
            }
        }
    }

    func clearStatusMessage() { statusMessage = nil }

    /// JPEG of the newest camera frame (max edge 1280 px), upright for the given interface orientation.
    func latestJPEG(landscape: Bool) -> Data? {
        guard let buffer = lastCaptured, let ci = MetalContext.ciContext else { return nil }
        var image = CIImage(cvPixelBuffer: buffer)
        if !landscape { image = image.oriented(.right) }
        let scale = min(1, 1280 / max(image.extent.width, image.extent.height))
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ci.jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), options: [:])
    }

    // MARK: ARSessionDelegate

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handle(frame: frame) }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated { self.handle(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated { self.handle(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        let code = (error as? ARError)?.code
        MainActor.assumeIsolated { self.handleFailure(code: code, message: message) }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            self.statusMessage = "AR session interrupted."
            self.onInterrupted?()
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated { self.statusMessage = nil }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    /// A failed session stops delivering frames. Camera denied → say so (no retry loop); anything else →
    /// re-run with fewer extras (front camera off first, then lean world tracking only).
    private func handleFailure(code: ARError.Code?, message: String) {
        if code == .cameraUnauthorized {
            cameraDenied = true
            isRunning = false
            statusMessage = "Camera access is off — allow it in Settings › SpatialOS › Camera."
            return
        }
        failureCount += 1
        statusMessage = "AR error: \(message) — restarting the camera."
        guard isRunning else { return }
        fullFeatures = false
        firstFrameUptime = nil
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        session.run(makeConfiguration(initialMap: nil), options: [])
    }

    private func handle(frame: ARFrame) {
        let uptime = ProcessInfo.processInfo.systemUptime
        lastFrameUptime = uptime
        watchdogTimeout = 3
        if firstFrameUptime == nil {
            firstFrameUptime = uptime
            onCameraLive?()
        } else if !fullFeatures, let first = firstFrameUptime, uptime - first >= 1 {
            enableFullFeatures()
        }
        cameraTransform = frame.camera.transform
        lastCaptured = frame.capturedImage
        if let light = frame.lightEstimate {
            ambientIntensity = Float(light.ambientIntensity)
            colorTemperature = Float(light.ambientColorTemperature)
        }

        let newMapping = frame.worldMappingStatus
        if newMapping != mappingStatus {
            mappingStatus = newMapping
            mappingText = Self.describe(newMapping)
        }

        let normal: Bool
        let text: String
        switch frame.camera.trackingState {
        case .normal: normal = true; text = "Tracking"
        case .notAvailable: normal = false; text = "Unavailable"
        case .limited(let reason):
            normal = false
            switch reason {
            case .initializing: text = "Initializing"
            case .excessiveMotion: text = "Move slower"
            case .insufficientFeatures: text = "Low detail"
            case .relocalizing: text = "Relocalizing"
            @unknown default: text = "Limited"
            }
        }
        if text != trackingText { trackingText = text }
        trackingNormal = normal
        if normal { hasHadNormalTracking = true }
        updateReconstructionPolicy(now: frame.timestamp)
        if normal, !isRelocalized {
            isRelocalized = true
            statusMessage = "Room relocalized — windows restored."
        }
        if normal, pendingRestore, isRelocalized {
            pendingRestore = false
            onReadyToRestoreLayout?()
        }

        let gazeNow = gazeSample.map { frame.timestamp - $0.timestamp < 0.25 } ?? false
        if gazeNow != faceGazeActive { faceGazeActive = gazeNow }

        onFrame?(frame)
    }

    // MARK: LiDAR power policy

    /// Keeps the LiDAR mesh updating only while the room is still being scanned, then freezes it; wakes
    /// it for ~8 s whenever the user walks more than 0.5 m from where it was frozen. Also off when hot.
    private func updateReconstructionPolicy(now: TimeInterval) {
        guard fullFeatures, failureCount < 2, ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { return }
        let position = cameraTransform.translation
        let hot = ThermalGovernor.shared.level >= .serious
        if reconstructionOn {
            let burstOver = reconstructionBurstUntil == 0 || now > reconstructionBurstUntil
            let settled = mappingStatus == .mapped && trackingNormal && now - reconstructionStateTime > 20
            if (settled && burstOver) || (hot && trackingNormal) {
                setSceneReconstruction(false, now: now, position: position)
            }
        } else if !hot, simd_distance(position, reconstructionAnchorPosition) > 0.5 {
            reconstructionBurstUntil = now + 8
            setSceneReconstruction(true, now: now, position: position)
        }
    }

    private func setSceneReconstruction(_ on: Bool, now: TimeInterval, position: SIMD3<Float>) {
        guard on != reconstructionOn else { return }
        reconstructionOn = on
        reconstructionStateTime = now
        reconstructionAnchorPosition = position
        // Re-running with the same session keeps tracking and anchors (no reset options).
        session.run(makeConfiguration(initialMap: nil), options: [])
    }

    // MARK: Window anchors

    func addAnchor(transform: simd_float4x4) -> UUID {
        let anchor = ARAnchor(name: "spatialos.window", transform: transform)
        session.add(anchor: anchor)
        return anchor.identifier
    }

    func removeAnchor(_ id: UUID) {
        if let anchor = session.currentFrame?.anchors.first(where: { $0.identifier == id }) {
            session.remove(anchor: anchor)
        }
    }

    private func handle(anchors: [ARAnchor]) {
        var updates: [UUID: simd_float4x4] = [:]
        for anchor in anchors where anchor.name == "spatialos.window" { updates[anchor.identifier] = anchor.transform }
        if !updates.isEmpty { onWindowAnchorsUpdated?(updates) }
        for case let face as ARFaceAnchor in anchors where face.isTracked {
            let faceT = face.transform
            let left = face.leftEyeTransform.columns.3.xyz
            let right = face.rightEyeTransform.columns.3.xyz
            let eyeMid = (left + right) * 0.5
            let look = face.lookAtPoint
            let originWorld = (faceT * SIMD4<Float>(eyeMid, 1)).xyz
            let targetWorld = (faceT * SIMD4<Float>(look, 1)).xyz
            let dir = targetWorld - originWorld
            guard simd_length(dir) > 1e-5 else { continue }
            gazeSample = GazeSample(ray: Ray(origin: originWorld, direction: dir),
                                    timestamp: ProcessInfo.processInfo.systemUptime)
        }
    }

    private static func describe(_ s: ARFrame.WorldMappingStatus) -> String {
        switch s {
        case .notAvailable: return "Not available"
        case .limited: return "Limited"
        case .extending: return "Extending"
        case .mapped: return "Mapped"
        @unknown default: return "Unknown"
        }
    }
}
