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

    /// Called on every frame on the main actor (hand tracking input etc.).
    @ObservationIgnored var onFrame: (@MainActor (ARFrame) -> Void)?
    /// Called once tracking becomes normal after a (re)start so persisted windows can be restored.
    @ObservationIgnored var onReadyToRestoreLayout: (@MainActor () -> Void)?

    var enableFaceGaze = true

    func attach(to arView: ARView) {
        session = arView.session
        session.delegate = self
        session.delegateQueue = .main
        lidarActive = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    // MARK: Session lifecycle

    func start(restoringSavedMap: Bool) async {
        var map: ARWorldMap?
        if restoringSavedMap, let data = await WorldMapStore.shared.loadMap() {
            map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data)
            if map == nil { statusMessage = "Saved room map could not be read; starting fresh." }
        }
        hasSavedMap = await WorldMapStore.shared.hasMap()
        pendingRestore = true
        isRelocalized = (map == nil)
        let config = makeConfiguration(initialMap: map)
        session.run(config, options: map == nil ? [] : [.resetTracking, .removeExistingAnchors])
        if map != nil { statusMessage = "Look around to relocalize your saved room…" }
        startAutosave()
    }

    func pause() {
        autosaveTask?.cancel()
        session.pause()
    }

    func resetSpace() async {
        await WorldMapStore.shared.clear()
        hasSavedMap = false
        pendingRestore = false
        session.run(makeConfiguration(initialMap: nil), options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
        statusMessage = "Space reset."
    }

    private func makeConfiguration(initialMap: ARWorldMap?) -> ARWorldTrackingConfiguration {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.isLightEstimationEnabled = true
        config.environmentTexturing = .automatic
        if reconstructionOn, ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        // LiDAR scene depth: real walls / objects hide virtual windows behind them.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        if enableFaceGaze, ARWorldTrackingConfiguration.supportsUserFaceTracking {
            config.userFaceTrackingEnabled = true
        }
        // Hands / people stay in front of virtual content and feed the VR person overlay.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation) {
            config.frameSemantics.insert(.personSegmentation)
        }
        config.initialWorldMap = initialMap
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
        MainActor.assumeIsolated { self.statusMessage = "AR error: \(message)" }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { self.statusMessage = "AR session interrupted." }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated { self.statusMessage = nil }
    }

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    private func handle(frame: ARFrame) {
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
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { return }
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
