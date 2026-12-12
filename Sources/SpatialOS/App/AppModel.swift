@preconcurrency import ARKit
@preconcurrency import AVFoundation
import Observation
import QuartzCore
import RealityKit
import SwiftUI
import UIKit

enum TrackpadTarget: Equatable {
    case spatial            // glasses mode: moves the spatial pointer
    case pc                 // mirrors relative mouse input to the PC
}

/// Central coordinator: owns the runtime services and routes input (touch, air pinch, gaze,
/// trackpad) to the window manager.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // MARK: Services
    let haptics: HapticsEngine
    let audio: SpatialAudioEngine
    let ar = ARSessionController()
    let windows: SpatialWindowManager
    let hands = HandGestureTracker()
    let mirror = MirrorSession()
    let glasses = GlassesManager.shared
    let primaryBinding = SpatialSceneBinding(isPrimary: true)
    let environments = ImmersiveEnvironmentManager()
    let vr = VRModeController()
    let panels = PanelCoordinator()
    let assistant = SpatialVisionAssistant()
    let cameraControl = CameraControlBridge()
    let textInput = SpatialTextInputBridge()

    // MARK: UI state
    var showQRScanner = false
    var showSettings = false
    var showURLEntry = false
    var showWorkspaces = false
    /// Saved Spatial Workspaces (newest first).
    private(set) var workspaces: [SpatialWorkspace] = []
    var keyboardTarget: KeyboardTarget?
    /// Gaze-dwell fallback while no hand is visible to the back camera.
    var dwellFallback = true
    var trackpadTarget: TrackpadTarget?
    var toast: String?
    var framesPerSecond = 0
    var showSceneMesh = false {
        didSet { applyDebugOptions() }
    }
    var gazeEnabled = true {
        didSet { ar.enableFaceGaze = gazeEnabled }
    }
    /// Camera access was refused (or is restricted): the live room cannot be shown until it is allowed.
    private(set) var cameraAccessDenied = false
    private(set) var glassesActive = false
    private(set) var vrActive = false
    private(set) var answerState: AnswerCardState?
    private(set) var notifications: [AppNotification] = []
    /// Orientation the app currently allows (portrait; landscape-right inside a VR headset).
    var orientationMask: UIInterfaceOrientationMask = .portrait

    // MARK: Runtime state
    @ObservationIgnored weak var arView: ARView?
    private let driver = DisplayLinkDriver()
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var fpsWindowStart: CFTimeInterval = 0
    @ObservationIgnored private var fpsFrames = 0
    @ObservationIgnored private var smoothedGaze: Ray?
    @ObservationIgnored private var smoothedLighting = RoomLighting()
    @ObservationIgnored private var glassesViewer = ViewerPose(transform: matrix_identity_float4x4)
    @ObservationIgnored var glassesCursor = CGPoint(x: 0.5, y: 0.5)
    @ObservationIgnored private var savedBrightness: CGFloat?
    @ObservationIgnored private var layoutSaveTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var trackpadDragging = false
    @ObservationIgnored private var started = false
    /// The Camera Control sliders run their own (input-less) AVCaptureSession; it is started only after
    /// ARKit's camera is streaming so it can never contend with ARKit's capture at launch.
    @ObservationIgnored private var cameraControlsStarted = false
    @ObservationIgnored private var dwellTarget: String?
    @ObservationIgnored private var dwellElapsed: Float = 0
    @ObservationIgnored private var dwellCooldownUntil: CFTimeInterval = 0
    @ObservationIgnored private var occlusionEnabled = true
    @ObservationIgnored private var preVRHandsEnabled = true
    /// Gaze dwell needed to click a control (keyboard keys are faster, see `updateDwell`).
    static let dwellDuration: Float = 1.2
    @ObservationIgnored private let motionHead = MotionHeadTracker()
    /// Head pose while ARKit runs, computed once per tick: ARKit's pose, or — while tracking is limited /
    /// relocalizing — the gyro continuing from the last good ARKit pose (see `updateARViewer`).
    @ObservationIgnored private var arViewerTransform: simd_float4x4?
    @ObservationIgnored private var gyroFallbackActive = false
    /// Blend from the gyro pose back onto ARKit's when tracking recovers (no jump): start pose and progress 0…1.
    @ObservationIgnored private var recoverFrom: simd_float4x4?
    @ObservationIgnored private var recoverProgress: Float = 1
    /// While the gyro drives the head in AR mode: `ar.cameraTransform · inverse(viewer)`, applied to the scene
    /// root so the content is drawn as seen from the gyro head even though `ARView` renders from ARKit's camera.
    /// Identity otherwise.
    @ObservationIgnored private var sceneCompensation = matrix_identity_float4x4
    @ObservationIgnored private var sceneCompensated = false
    @ObservationIgnored private let thermal = ThermalGovernor.shared
    /// ARKit (camera + LiDAR) is switched off: inside the VR headset, or in a fully immersive world.
    /// The head pose then comes from the gyroscope.
    @ObservationIgnored private var arSuspended = false
    /// Gyroscope-driven camera for the phone's own view while ARKit is suspended (non-AR render mode).
    @ObservationIgnored private let primaryCamera = PerspectiveCamera()
    @ObservationIgnored private let primaryCameraAnchor = AnchorEntity(world: .zero)
    @ObservationIgnored private var windowAnchors: [UUID: UUID] = [:]   // anchor id → window id
    @ObservationIgnored private var lastPanelHit: PanelHit?
    @ObservationIgnored private var lastWindowHit: WindowHit?
    private(set) var trackingFrozen = false
    /// Mirrors `panels.home.isOpen` for SwiftUI (the dock's Apps glyph).
    private(set) var homeOpen = false
    @ObservationIgnored private var cachedControlCenter: ControlCenterState?
    @ObservationIgnored private var cachedControlCenterTime: CFTimeInterval = 0
    @ObservationIgnored private var keyboardHighlight: String?
    @ObservationIgnored private var twoHandWindowID: UUID?
    @ObservationIgnored private var pinchWindowID: UUID?
    /// The current air pinch was held still on a page and became a window move.
    @ObservationIgnored private var handPinchPromoted = false
    /// 0…1 smoothed air-pinch amount driving the 3D hand cursor ring.
    @ObservationIgnored private var handPinchVisual: Float = 0
    /// Air pinch held this long without moving on a page grabs the window.
    static let pinchHoldToGrab: TimeInterval = 0.45

    var handCursor: CGPoint? { hands.cursor }

    private init() {
        let haptics = HapticsEngine()
        let audio = SpatialAudioEngine()
        self.haptics = haptics
        self.audio = audio
        self.windows = SpatialWindowManager(haptics: haptics, audio: audio)
        windows.bindings = [primaryBinding]
        wireCallbacks()
    }

    // MARK: Wiring

    private func wireCallbacks() {
        ar.onFrame = { [weak self] frame in
            guard let self else { return }
            if self.vrActive {
                self.vr.process(frame: frame, immersion: self.environments.immersion)
            } else if let view = self.arView {
                // Straight from `session(_:didUpdate:)`: one Vision pass every 1/15 s, off the main thread.
                let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
                self.hands.submit(frame: frame, viewportSize: view.bounds.size, orientation: orientation)
            }
        }
        ar.onCameraLive = { [weak self] in
            guard let self, !self.cameraControlsStarted else { return }
            self.cameraControlsStarted = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.cameraControl.configureControls(depth: 1.6, immersionIndex: 0)
            }
        }
        ar.onReadyToRestoreLayout = { [weak self] in
            guard let self else { return }
            Task { await self.windows.restoreLayout(viewer: self.currentViewer) }
        }

        // Air pinch is its own pointer stream (`.hand`), independent of fingers on the screen (`.touch`).
        hands.onPinchBegan = { [weak self] p in
            guard let self else { return }
            // Glass click + light haptic on every air pinch.
            let v = self.currentViewer
            self.audio.playUI(.glassClick, at: v.position + v.forward * 0.6)
            self.haptics.play(.pinchDown)
            self.handPinchPromoted = false
            self.pointerBegan(screenPoint: p, source: .hand)
        }
        hands.onPinchMoved = { [weak self] p in self?.pointerMoved(screenPoint: p, source: .hand) }
        hands.onPinchEnded = { [weak self] p in self?.pointerEnded(screenPoint: p, cancelled: false, source: .hand) }
        hands.onPinchCancelled = { [weak self] p in self?.pointerEnded(screenPoint: p, cancelled: true, source: .hand) }
        hands.onOpenPalm = { [weak self] in self?.toggleControlCenter() }
        hands.onTwoHandBegan = { [weak self] in
            guard let self else { return }
            self.twoHandWindowID = self.windows.gazeWindowID ?? self.windows.focusedID
            self.haptics.play(.pinchDown)
        }
        hands.onTwoHandScale = { [weak self] factor in
            guard let self, let id = self.twoHandWindowID else { return }
            self.windows.scale(id, by: Float(factor.clamped(to: 0.9...1.1)), haptic: false)
        }
        hands.onTwoHandEnded = { [weak self] in
            self?.twoHandWindowID = nil
            self?.haptics.play(.snap)
        }
        textInput.onAssistantSubmit = { [weak self] question in self?.assistant.ask(question) }
        textInput.onStatus = { [weak self] message in self?.announce(message) }

        mirror.onConnected = { [weak self] content in
            guard let self else { return }
            self.windows.openMirror(content: content, viewer: self.currentViewer)
            self.showQRScanner = false
            self.announce("Connected to \(content.title)")
        }
        mirror.onDisconnected = { [weak self] in
            guard let self else { return }
            for w in self.windows.windows where w.kind == .mirror { self.windows.close(w.id) }
            if self.trackpadTarget == .pc { self.trackpadTarget = self.glassesActive ? .spatial : nil }
        }

        windows.onRequestKeyboard = { [weak self] window in self?.toggleKeyboard(for: window) }
        windows.onRequestTrackpad = { [weak self] _ in self?.trackpadTarget = .pc }
        windows.onWindowsChanged = { [weak self] in self?.scheduleLayoutSave() }
        // Tapping a text field inside a page opens the 3D keyboard under that window; tapping elsewhere
        // in the same page closes it again. Nothing else opens it except the keyboard buttons.
        windows.onWebTextFieldTap = { [weak self] window, editable in
            guard let self, let web = window.content as? WebWindowContent else { return }
            if editable {
                if !self.textInput.isTypingIntoPage(web) {
                    self.textInput.present(.webPage(web), title: web.title)
                    self.haptics.play(.tap)
                }
            } else if self.textInput.isTypingIntoPage(web) {
                self.textInput.dismiss()
            }
        }

        assistant.captureRoom = { [weak self] in
            guard let self else { return nil }
            return self.ar.latestJPEG(landscape: self.vrActive)
        }
        assistant.captureWindow = { [weak self] in
            guard let self else { return nil }
            let w = self.windows.window(self.windows.gazeWindowID) ?? self.windows.focusedWindow
            return w?.content.texture.snapshotJPEG()
        }
        assistant.onStatus = { [weak self] message in self?.announce(message) }
        assistant.onAnswer = { [weak self] question, answer in
            guard let self else { return }
            let arabic = LocalVisionAnalyzer.dominantLanguage(of: answer) == "ar"
            self.answerState = AnswerCardState(question: question, answer: answer,
                                               cloud: self.assistant.isCloudAnswer, speaking: false, arabic: arabic)
            self.panels.showAnswer(until: CACurrentMediaTime() + 40)
        }

        cameraControl.onDepth = { [weak self] distance in
            guard let self, let id = self.windows.focusedWindow?.id else { return }
            self.windows.setDistance(id, to: distance, viewer: self.currentViewer)
        }
        cameraControl.onImmersionIndex = { [weak self] index in
            self?.environments.setImmersion(Float(index) / 4)
        }
        cameraControl.onPin = { [weak self] in
            guard let self, let w = self.windows.focusedWindow else { return }
            let pinned = self.windows.togglePin(w.id)
            self.announce(pinned ? "\(w.title) pinned" : "\(w.title) unpinned")
        }
        cameraControl.onNudge = { [weak self] direction in
            guard let self else { return }
            // Inside the headset the volume buttons are an instant click on whatever you are looking at.
            if self.vrActive { self.clickAtGaze(); return }
            guard let id = self.windows.focusedWindow?.id else { return }
            self.windows.nudgeDistance(id, by: Float(direction) * 0.2, viewer: self.currentViewer)
        }

        windows.onWindowSettled = { [weak self] window in self?.reanchor(window) }
        windows.onWindowRemoved = { [weak self] window in
            guard let self else { return }
            // The keyboard never outlives the window it types into.
            if let web = self.textInput.webContent, web === window.content { self.textInput.dismiss() }
            if self.textInput.isTargetingPC, window.kind == .mirror { self.textInput.dismiss() }
            guard let anchor = window.anchorIdentifier else { return }
            self.ar.removeAnchor(anchor)
            self.windowAnchors[anchor] = nil
        }
        ar.onWindowAnchorsUpdated = { [weak self] updates in
            guard let self, !self.trackingFrozen, !self.arSuspended else { return }
            for (anchorID, transform) in updates {
                guard let windowID = self.windowAnchors[anchorID], let w = self.windows.window(windowID),
                      !self.windows.isInteracting(windowID), !w.isCinema else { continue }
                let position = transform.translation
                if simd_distance(position, w.targetPosition) > 0.002 {
                    w.targetPosition = position
                    // Heading only: ARKit's refined anchor rotation may carry a little pitch / roll.
                    w.targetOrientation = yawOnly(simd_quatf(transform))
                }
            }
        }

        glasses.onConnected = { [weak self] controller in self?.enterGlassesMode(controller) }
        glasses.onDisconnected = { [weak self] in self?.exitGlassesMode() }
    }

    // MARK: Attach / start

    func attach(arView view: ARView) {
        arView = view
        view.automaticallyConfigureSession = false
        // Always launch into the live room: AR camera mode, camera-feed background, 0 % immersion.
        view.cameraMode = .ar
        view.environment.background = .cameraFeed()
        view.renderOptions.insert(.disableMotionBlur)
        view.renderOptions.insert(.disableDepthOfField)
        view.environment.sceneUnderstanding.options = [.occlusion, .receivesLighting]
        view.environment.lighting.intensityExponent = 0.8
        ar.attach(to: view)
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(primaryBinding.root)
        view.scene.addAnchor(anchor)
        primaryCamera.camera.fieldOfViewInDegrees = 62
        primaryCamera.camera.near = 0.05
        primaryCamera.camera.far = 80
        primaryCameraAnchor.addChild(primaryCamera)
        primaryCameraAnchor.isEnabled = false
        view.scene.addAnchor(primaryCameraAnchor)
        applyDebugOptions()
        cameraControl.install(on: view)
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        audio.start()
        glasses.startMonitoring()
        ar.enableFaceGaze = gazeEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        motionHead.start()                   // 60 Hz gyro, always on: AR tracking-loss fallback, VR, 360° worlds
        // Launch state: the live camera feed only — 0 % immersion, no 360° world, no grey backdrop.
        environments.resetToPassthrough()
        // The camera starts synchronously, before anything else is loaded (the saved room map follows in the
        // background and relocalizes the session when it arrives).
        startCameraWhenAuthorized()
        Task { [weak self] in
            let saved = await WorldMapStore.shared.loadWorkspaces()
            self?.workspaces = saved
        }
        driver.onTick = { [weak self] link in self?.tick(link) }
        driver.start()
    }

    /// Runs ARKit at once when camera access is granted; asks first when it was never asked; otherwise shows
    /// the "camera access is off" card instead of an unexplained black screen.
    private func startCameraWhenAuthorized() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraAccessDenied = false
            ar.start(restoringSavedMap: true)
        case .notDetermined:
            // Async form: AVFoundation answers on its own queue; we resume on the main actor.
            Task { @MainActor [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self else { return }
                if granted {
                    self.cameraAccessDenied = false
                    self.ar.start(restoringSavedMap: true)
                } else {
                    self.cameraAccessDenied = true
                }
            }
        case .denied, .restricted:
            cameraAccessDenied = true
        @unknown default:
            ar.start(restoringSavedMap: true)
        }
    }

    /// "Open Settings" on the camera-access card.
    func openCameraSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func applyDebugOptions() {
        arView?.debugOptions = showSceneMesh ? [.showSceneUnderstanding] : []
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            motionHead.stop()
            Task {
                await ar.saveWorldMap()
                await windows.saveLayout()
            }
        case .active:
            audio.start()
            guard started else { return }
            // Continue the head from where it was (the anchor is re-latched on the first stable sample).
            if arSuspended { motionHead.start(from: motionHead.pose) } else { motionHead.start() }
            if cameraAccessDenied || ar.cameraDenied {
                // The user may have just allowed the camera in Settings.
                if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { startCameraWhenAuthorized() }
            } else if !arSuspended, !glassesActive, !vrActive, !showQRScanner {
                ar.resumeAfterForeground(now: ProcessInfo.processInfo.systemUptime)
            }
        default:
            break
        }
    }

    // MARK: Viewer

    var currentViewer: ViewerPose {
        if glassesActive { return glassesViewer }
        if arSuspended { return ViewerPose(transform: motionHead.pose) }
        return ViewerPose(transform: arViewerTransform ?? ar.cameraTransform)
    }

    /// Interface orientation of the phone's own view (portrait, or landscape-right inside a headset).
    private var interfaceOrientation: UIInterfaceOrientation {
        arView?.window?.windowScene?.interfaceOrientation ?? .portrait
    }

    /// ARKit-mode head pose. Tracking normal → ARKit's pose, and the gyro anchor follows it every tick. Tracking
    /// `.limited` / `.relocalizing` → the gyro (60 Hz, SLERP-smoothed) keeps turning the head from the last good
    /// pose, so looking around never freezes in dim light. When tracking recovers, the pose glides back onto
    /// ARKit's over 0.3 s instead of jumping.
    private func updateARViewer(dt: Float) {
        guard !arSuspended, !glassesActive else {
            arViewerTransform = nil
            gyroFallbackActive = false
            recoverFrom = nil
            return
        }
        let arPose = ar.cameraTransform
        if ar.hasHadNormalTracking, !ar.trackingNormal, motionHead.isTracking {
            gyroFallbackActive = true
            recoverFrom = nil
            arViewerTransform = motionHead.pose
            return
        }
        if gyroFallbackActive {
            gyroFallbackActive = false
            recoverFrom = arViewerTransform
            recoverProgress = 0
        }
        motionHead.rebase(to: arPose)
        if let from = recoverFrom, recoverProgress < 1 {
            recoverProgress = min(recoverProgress + dt / 0.3, 1)
            let t = recoverProgress * recoverProgress * (3 - 2 * recoverProgress)
            let rotation = simd_slerp(simd_quatf(from), simd_quatf(arPose), t)
            let position = simd_mix(from.translation, arPose.translation, SIMD3<Float>(repeating: t))
            arViewerTransform = simd_float4x4(translation: position, rotation: simd_normalize(rotation))
            if recoverProgress >= 1 { recoverFrom = nil }
        } else {
            arViewerTransform = arPose
        }
    }

    /// Makes the gyro head visible in AR mode: during the fallback (and the blend back) the whole scene root is
    /// moved by `C_ar · C_viewer⁻¹`, so ARKit's render camera sees the content exactly as the gyro head would.
    private func updateSceneCompensation() {
        let active = !arSuspended && !glassesActive && (gyroFallbackActive || recoverFrom != nil)
        if active, let viewer = arViewerTransform {
            sceneCompensation = ar.cameraTransform * viewer.inverse
            sceneCompensated = true
            primaryBinding.root.transform = Transform(matrix: sceneCompensation)
        } else if sceneCompensated {
            sceneCompensated = false
            sceneCompensation = matrix_identity_float4x4
            primaryBinding.root.transform = .identity
        }
    }

    /// An ARKit world-space ray → the scene's content space (undoes `sceneCompensation`).
    private func contentRay(origin: SIMD3<Float>, direction: SIMD3<Float>) -> Ray {
        guard sceneCompensated else { return Ray(origin: origin, direction: direction) }
        let inverse = sceneCompensation.inverse
        return Ray(origin: (inverse * SIMD4<Float>(origin, 1)).xyz, direction: (inverse * SIMD4<Float>(direction, 0)).xyz)
    }

    /// Re-centres the gyro head in front of the user (VR / fully immersive worlds).
    func recenterHead() {
        guard arSuspended else { return }
        motionHead.recenter()
        haptics.play(.snap)
    }

    // MARK: Anchors, tracking freeze, power

    /// Locks a window to the real room with an ARAnchor (replaced whenever the window settles); ARKit keeps
    /// refining it from the LiDAR map.
    private func reanchor(_ window: SpatialWindow) {
        guard !vrActive, !glassesActive, !arSuspended else { return }
        if let old = window.anchorIdentifier {
            ar.removeAnchor(old)
            windowAnchors[old] = nil
        }
        let transform = simd_float4x4(translation: window.targetPosition, rotation: window.targetOrientation)
        let id = ar.addAnchor(transform: transform)
        window.anchorIdentifier = id
        windowAnchors[id] = window.id
    }

    /// ARKit .limited / .relocalizing → hold every window exactly where it is (no anchor corrections,
    /// no dragging, no pose integration) until tracking is normal again.
    private func updateTrackingFreeze() {
        let frozen = ar.hasHadNormalTracking && !ar.trackingNormal && !vrActive && !glassesActive && !arSuspended
        if frozen != trackingFrozen {
            trackingFrozen = frozen
            windows.isFrozen = frozen
        }
    }

    /// The VR headset and fully immersive worlds do not need the camera or LiDAR: pause ARKit and track the
    /// head with the gyroscope (much less heat), resume when leaving VR / when immersion drops.
    ///
    /// Keyed on the user's intent (dial target), never on the smoothed fade value: the camera turns off only
    /// when the dial is set to 100 % (after the world has faded fully in) or in VR, and turns back on the
    /// moment the dial drops below 100 % or VR ends.
    private func updatePowerPolicy() {
        let fullWorld = environments.wantsFullImmersion && ar.hasHadNormalTracking
            && (arSuspended || environments.immersion >= 0.97)
        let wantSuspended = !glassesActive && (vrActive || fullWorld)
        if wantSuspended && !arSuspended {
            // Continue from the head pose in use right now (ARKit's, or the gyro's during a tracking loss).
            let from = currentViewer.transform
            arSuspended = true
            motionHead.start(from: from)
            ar.pause()
            hands.reset()
            setPrimaryViewGyroscopic(true)
        } else if !wantSuspended && arSuspended {
            arSuspended = false
            setPrimaryViewGyroscopic(false)
            if !glassesActive && !showQRScanner { ar.start(restoringSavedMap: false) }
        }
    }

    /// Worlds menu "Real room": the live camera immediately (no fade-out of the world).
    func showRealRoom() {
        restoreLivePassthrough()
    }

    /// Live camera, now: no world, 0 % immersion, AR camera mode with the camera-feed background, ARKit
    /// running (re-run even if it already was, so a stalled camera never leaves a grey / frozen backdrop).
    private func restoreLivePassthrough() {
        environments.resetToPassthrough()
        let wasSuspended = arSuspended
        updatePowerPolicy()                      // resumes ARKit when it was suspended
        guard !glassesActive, !showQRScanner, !arSuspended else { return }
        setPrimaryViewGyroscopic(false)
        if !wasSuspended || !ar.isRunning { ar.start(restoringSavedMap: false) }
    }

    /// While ARKit is off the phone's own view cannot follow the frozen AR camera, so it renders the scene
    /// in non-AR mode through `primaryCamera`, which `tick` drives with the gyroscope pose.
    private func setPrimaryViewGyroscopic(_ enabled: Bool) {
        guard let view = arView else { return }
        if enabled {
            primaryCamera.transform = Transform(matrix: motionHead.renderTransform(for: interfaceOrientation))
            primaryCameraAnchor.isEnabled = true
            view.cameraMode = .nonAR
            view.environment.background = .color(.black)
        } else {
            primaryCameraAnchor.isEnabled = false
            if view.cameraMode != .ar { view.cameraMode = .ar }
            view.environment.background = .cameraFeed()
        }
    }

    /// Instant click at the current gaze target (volume buttons in VR).
    private func clickAtGaze() {
        haptics.play(.tap)
        audio.playUI(.glassClick, at: lastPanelHit?.point ?? lastWindowHit?.point ?? currentViewer.position)
        if let ph = lastPanelHit, let button = ph.button {
            handlePanelButton(panel: ph.panel.id, button: button.id)
        } else if let wh = lastWindowHit, let w = windows.window(wh.windowID) {
            switch wh.region {
            case .bar(let control?): windows.perform(control, on: w.id, viewer: currentViewer)
            case .content:
                w.content.pointerBegan(u: wh.u, v: wh.v)
                w.content.pointerEnded(u: wh.u, v: wh.v, cancelled: false)
            default: break
            }
        }
    }

    // MARK: Frame tick (120 Hz) — render, touch, gaze; web capture runs on its own 30 Hz clock

    private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTick == 0 ? Float(1.0 / 120.0) : Float(min(max(now - lastTick, 0.0005), 0.05))
        lastTick = now

        fpsFrames += 1
        if now - fpsWindowStart >= 1 {
            framesPerSecond = fpsFrames
            fpsFrames = 0
            fpsWindowStart = now
        }

        driver.setMaximumFramesPerSecond(thermal.maxFramesPerSecond)
        updateTrackingFreeze()
        updatePowerPolicy()
        // Camera watchdog: ARKit should be streaming but no frame arrived → run it again.
        if !arSuspended, !glassesActive, !showQRScanner,
           ar.restartIfStalled(now: ProcessInfo.processInfo.systemUptime) {
            setPrimaryViewGyroscopic(false)
        }
        updateARViewer(dt: dt)
        updateSceneCompensation()
        let viewer = currentViewer
        // The pose is in ARKit's (landscape sensor) camera frame; the render camera is turned to the screen.
        if arSuspended { primaryCamera.transform = Transform(matrix: motionHead.renderTransform(for: interfaceOrientation)) }
        let target = RoomLighting(intensityLumens: ar.ambientIntensity, kelvin: ar.colorTemperature)
        let k = smoothingFactor(rate: 2, dt: dt)
        smoothedLighting = RoomLighting(ambient: lerp(smoothedLighting.ambient, target.ambient, k),
                                        warmth: lerp(smoothedLighting.warmth, target.warmth, k))
        // Worlds tint the window glass with their own ambient light.
        let world = environments.lightingInfluence
        let lighting = RoomLighting(ambient: lerp(smoothedLighting.ambient, world.ambient, world.weight),
                                    warmth: lerp(smoothedLighting.warmth, world.warmth, world.weight))

        let ray = hoverRay(viewer: viewer, dt: dt)
        let envState = environments.update(dt: dt, now: now, viewer: viewer.position, viewerForward: viewer.forward,
                                           windows: windows.windows,
                                           focusedID: windows.gazeWindowID ?? windows.focusedID, pointerRay: ray)
        updateOcclusion(immersion: environments.immersion)

        panels.update(dt: dt, now: now, viewer: viewer, state: panelState(now: now))
        let panelHit = panelInteractionEnabled ? panels.hit(ray) : nil
        let windowHit = windows.nearestHit(ray)
        lastWindowHit = windowHit
        let panelWins = panelHit != nil && panelHit!.distance <= (windowHit?.distance ?? .greatestFiniteMagnitude)
        lastPanelHit = panelWins ? panelHit : nil
        for p in panels.all { p.hoverGlow += (((panelWins && panelHit?.panel === p) ? 1 : 0) - p.hoverGlow) * 0.2 }
        keyboardHighlight = (panelWins && panelHit?.panel === panels.keyboard) ? panelHit?.button?.id : nil
        panels.dockHighlight = (panelWins && panelHit?.panel === panels.dock) ? panelHit?.button?.id : nil
        panels.home.barHighlight = (panelWins && panelHit?.panel === panels.home.bar) ? panelHit?.button?.id : nil
        if homeOpen != panels.home.isOpen { homeOpen = panels.home.isOpen }
        let dwell = updateDwell(dt: dt, now: now, panelHit: panelWins ? panelHit : nil, windowHit: windowHit)

        // 3D air cursor: a ring in space along the hand ray (on the window / panel it points at, else 1 m
        // out), tightening into a glowing ring while pinching.
        let showHandCursor = !vrActive && !glassesActive && hands.handVisible && hands.cursor != nil
        handPinchVisual += ((hands.isPinching || hands.isTwoHand ? 1 : 0) - handPinchVisual) * smoothingFactor(rate: 18, dt: dt)
        updatePinchHold(ray: ray, viewer: viewer)

        windows.tick(dt: dt, now: now, viewer: viewer, gazeRay: ray, lighting: lighting,
                     panels: panels.all, environment: envState, dwell: dwell,
                     reticleScale: vrActive ? 1.5 : 1, reticleOverride: panelWins ? panelHit?.point : nil,
                     reticleFallbackDistance: vrActive ? 1.6 : (showHandCursor ? 1.0 : nil),
                     reticlePinch: showHandCursor ? handPinchVisual : 0, reticleHandCursor: showHandCursor)
        if vrActive { vr.setViewer(viewer) }
    }

    /// Air pinch held still on a page for `pinchHoldToGrab` seconds picks the window up (then the hand moves
    /// it, spring-damped); a quick pinch stays a click and a moving pinch stays a scroll.
    private func updatePinchHold(ray: Ray, viewer: ViewerPose) {
        guard hands.isPinching, !hands.isTwoHand, !handPinchPromoted, !hands.pinchDragEngaged,
              windows.isOnContent(.hand),
              ProcessInfo.processInfo.systemUptime - hands.pinchStartTime >= Self.pinchHoldToGrab else { return }
        handPinchPromoted = true
        if windows.promoteToDrag(source: .hand, ray: ray, viewer: viewer) {
            audio.playUI(.glassClick, at: viewer.position + viewer.forward * 0.6)
        }
    }

    // MARK: Panels, dwell click, VR

    private var panelInteractionEnabled: Bool {
        vrActive || glassesActive || panels.all.contains { $0.opacity > 0.3 }
    }

    /// Dwell click: always in VR; elsewhere only as the automatic fallback while no hand is visible.
    private var dwellEnabled: Bool {
        vrActive || (dwellFallback && hands.isEnabled && !hands.handVisible && !glassesActive)
    }

    /// Window the 3D keyboard docks under (the page / mirror it types into), if any.
    private var keyboardWindow: SpatialWindow? {
        if let web = textInput.webContent { return windows.window(containing: web) }
        if textInput.isTargetingPC { return windows.windows.first { $0.kind == .mirror } }
        return nil
    }

    private func panelState(now: CFTimeInterval) -> PanelContentState {
        let cc: ControlCenterState
        if let cached = cachedControlCenter, now - cachedControlCenterTime < 0.25 {
            cc = cached
        } else {
            cc = buildControlCenterState()
            cachedControlCenter = cc
            cachedControlCenterTime = now
        }
        var answer = answerState
        answer?.speaking = assistant.phase == .speaking

        panels.wantsKeyboard = textInput.isVisible
        var keyboard: KeyboardArtworkState?
        var placement: KeyboardPlacement?
        if textInput.isVisible {
            keyboard = KeyboardArtworkState(
                kind: textInput.kind, shift: textInput.shift, highlight: keyboardHighlight,
                title: textInput.title, draft: textInput.draft, returnLabel: textInput.returnLabel,
                listening: textInput.isDictating)
            placement = keyboardWindow.map { KeyboardPlacement.below($0) }
        }
        return PanelContentState(
            controlCenter: cc,
            calibration: CalibrationState(ipdMillimeters: vr.ipdMillimeters, lensStrength: vr.lensStrength),
            answer: answer,
            controlCenterEnabled: vrActive || glassesActive,
            keyboard: keyboard,
            keyboardPlacement: placement)
    }

    private func buildControlCenterState() -> ControlCenterState {
        let level = UIDevice.current.batteryLevel
        let battery = level < 0 ? 100 : Int((level * 100).rounded())
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        return ControlCenterState(
            time: Self.clockFormatter.string(from: Date()),
            batteryPercent: battery,
            charging: charging,
            environmentTitle: environments.current?.title ?? "World",
            immersionPercent: Int((environments.immersionTarget * 100).rounded()),
            notifications: notifications.prefix(3).map(\.text),
            listening: assistant.phase == .listening,
            cinema: windows.focusedWindow?.isCinema ?? false)
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Gaze-dwell click: stare at a button for 1.2 s and it fires (glass click + haptic). Entering a new
    /// target gives a light haptic tick so the reticle "reacts" before the ring fills.
    private func updateDwell(dt: Float, now: CFTimeInterval, panelHit: PanelHit?, windowHit: WindowHit?) -> Float {
        guard dwellEnabled else {
            dwellTarget = nil
            dwellElapsed = 0
            return 0
        }
        var key: String?
        if let ph = panelHit, let button = ph.button {
            key = "p|\(ph.panel.id)|\(button.id)"
        } else if panelHit == nil, vrActive, let wh = windowHit, case .bar(let control?) = wh.region {
            key = "w|\(wh.windowID.uuidString)|\(control.rawValue)"
        }
        if key != dwellTarget {
            dwellTarget = key
            dwellElapsed = 0
            if key != nil, vrActive { haptics.play(.gazeFocus) }
        }
        guard key != nil, now >= dwellCooldownUntil else { return 0 }
        // Keyboard keys fire faster (0.7 s) than other controls (1.2 s).
        let needed: Float = (key?.hasPrefix("p|keyboard|") ?? false) ? 0.7 : Self.dwellDuration
        dwellElapsed += dt
        if dwellElapsed >= needed {
            dwellElapsed = 0
            dwellCooldownUntil = now + 0.9
            haptics.play(.tap)
            audio.playUI(.glassClick, at: panelHit?.point ?? windowHit?.point ?? currentViewer.position)
            if let ph = panelHit, let button = ph.button {
                handlePanelButton(panel: ph.panel.id, button: button.id)
            } else if vrActive, let wh = windowHit, case .bar(let control?) = wh.region {
                windows.perform(control, on: wh.windowID, viewer: currentViewer)
            }
            return 1
        }
        return min(dwellElapsed / needed, 1)
    }

    func handlePanelButton(panel: String, button: String) {
        switch (panel, button) {
        case ("control-center", "home"): tidyWindows()
        case ("control-center", "apps"): toggleHome()
        case ("control-center", "environment"): environments.cycle()
        case ("control-center", "assistant"): assistant.toggleListening()
        case ("control-center", "cinema"):
            if let w = windows.focusedWindow { windows.toggleCinema(w.id, viewer: currentViewer) }
        case ("control-center", "dimmer"): environments.nudgeImmersion(by: -0.1)
        case ("control-center", "brighter"): environments.nudgeImmersion(by: 0.1)
        case ("control-center", "power"):
            if vrActive { exitVR() }
        case ("calibration", "ipd-"): vr.ipdMillimeters -= 1
        case ("calibration", "ipd+"): vr.ipdMillimeters += 1
        case ("calibration", "lens-"): vr.lensStrength -= 2
        case ("calibration", "lens+"): vr.lensStrength += 2
        case ("calibration", "done"):
            panels.hideCalibration()
            recenterHead()
        case ("answer", "close"):
            panels.hideAnswer()
            assistant.stopSpeaking()
        case ("dock", "apps"): toggleHome()
        case ("dock", "control"): toggleControlCenter()
        case ("dock", "exit"): exitVR()
        case ("dock", "ipd"):
            if panels.calibration.opacity > 0.3 { panels.hideCalibration() } else { panels.showCalibration(until: CACurrentMediaTime() + 30) }
        case ("dock", _) where button.hasPrefix("open:"):
            if let service = WebService(rawValue: String(button.dropFirst(5))) { open(service) }
        case ("answer", "type"): presentAssistantKeyboard()
        case ("keyboard", _): textInput.handleKey(button)
        case (let id, _) where id.hasPrefix("home"):
            handleHomeButton(button)
        case ("answer", "speak"):
            if assistant.phase == .speaking { assistant.stopSpeaking() } else { assistant.speak(assistant.answer) }
        default: break
        }
    }

    /// LiDAR occlusion would hide the 360° world behind real walls, so it is lifted while immersed.
    private func updateOcclusion(immersion: Float) {
        let want = immersion < 0.3
        guard want != occlusionEnabled, let view = arView else { return }
        occlusionEnabled = want
        view.environment.sceneUnderstanding.options = want ? [.occlusion, .receivesLighting] : [.receivesLighting]
    }

    /// Phone-in-headset mode. The camera and LiDAR are switched off (gyroscope head tracking, a 360° world as
    /// the backdrop), the phone's own AR view stops drawing the scene, and both eyes get an "Exit VR" button;
    /// a two-finger tap, the dock's Exit item or the control center's power button also leave.
    func enterVR() {
        guard !vrActive, !glassesActive else { return }
        preVRHandsEnabled = hands.isEnabled
        hands.isEnabled = false
        orientationMask = .landscapeRight
        VRModeController.requestOrientation(landscape: true)

        vrActive = true
        updatePowerPolicy()                          // ARKit off → gyroscope head pose from here on
        let controller = vr.start()
        controller.onBindingsChanged = { [weak self] bindings in
            self?.windows.bindings = bindings
        }
        controller.onExitRequested = { [weak self] in self?.exitVR() }
        controller.updateViewer(currentViewer)
        primaryBinding.root.isEnabled = false        // the hidden phone view renders nothing while in VR

        if environments.current == nil { environments.select(.imax) }
        environments.setImmersion(1)

        UIApplication.shared.isIdleTimerDisabled = true
        panels.showCalibration(until: CACurrentMediaTime() + 14)
        windows.arrangeInArc(viewer: currentViewer)
        cameraControl.install(on: controller.view)
        haptics.play(.windowOpen)
        announce("VR — look down for the dock · two-finger tap or Exit VR to leave")
    }

    func exitVR() {
        guard vrActive else { return }
        vrActive = false
        vr.stop()
        windows.bindings = [primaryBinding]
        primaryBinding.root.isEnabled = true
        orientationMask = .portrait
        VRModeController.requestOrientation(landscape: false)
        hands.isEnabled = preVRHandsEnabled
        UIApplication.shared.isIdleTimerDisabled = glassesActive
        panels.hideCalibration()
        panels.controlCenterPinned = false
        dwellTarget = nil

        // Always back to the live camera: immersion 0 %, no 360° world left on screen, ARKit re-run.
        restoreLivePassthrough()
        haptics.play(.snap)
        announce("VR mode off — live camera")
    }

    /// Ray used for hover focus. Priority: glasses cursor → hand → eye gaze → device centre (VR head gaze).
    private func hoverRay(viewer: ViewerPose, dt: Float) -> Ray {
        if glassesActive, let ray = glasses.controller?.ray(throughNormalized: glassesCursor) {
            return ray
        }
        if !vrActive, hands.handVisible, let c = hands.cursor, let ray = ray(through: c) {
            return ray
        }
        if gazeEnabled, !vrActive, !arSuspended, let sample = ar.gazeSample,
           ProcessInfo.processInfo.systemUptime - sample.timestamp < 0.3 {
            let k = smoothingFactor(rate: 9, dt: dt)
            if let previous = smoothedGaze {
                let origin = lerp(previous.origin, sample.ray.origin, k)
                let direction = lerp(previous.direction, sample.ray.direction, k)
                smoothedGaze = Ray(origin: origin, direction: direction)
            } else {
                smoothedGaze = sample.ray
            }
            if let g = smoothedGaze { return contentRay(origin: g.origin, direction: g.direction) }
        }
        smoothedGaze = nil
        return Ray(origin: viewer.position, direction: viewer.forward)
    }

    private func ray(through point: CGPoint) -> Ray? {
        guard let r = arView?.ray(through: point) else { return nil }
        return contentRay(origin: r.origin, direction: r.direction)
    }

    // MARK: Pointer input (touch + air pinch) — 3D raycast → window / panel / page

    /// Touch (`.touch`) and air pinch (`.hand`) run as independent pointer streams, so both work at once.
    func pointerBegan(screenPoint: CGPoint, source: PointerSource = .touch) {
        guard let r = ray(through: screenPoint) else { return }
        if panelInteractionEnabled, let ph = panels.hit(r), let button = ph.button,
           ph.distance <= (windows.nearestHit(r)?.distance ?? .greatestFiniteMagnitude) {
            haptics.play(.tap)
            audio.playUI(.glassClick, at: ph.point)
            handlePanelButton(panel: ph.panel.id, button: button.id)
            return
        }
        windows.pointerBegan(ray: r, viewer: currentViewer, source: source)
    }

    func pointerMoved(screenPoint: CGPoint, source: PointerSource = .touch) {
        guard let r = ray(through: screenPoint) else { return }
        windows.pointerMoved(ray: r, viewer: currentViewer, source: source)
    }

    func pointerEnded(screenPoint: CGPoint, cancelled: Bool, source: PointerSource = .touch) {
        windows.pointerEnded(ray: ray(through: screenPoint), viewer: currentViewer, cancelled: cancelled, source: source)
        scheduleLayoutSave()
    }

    /// Two-finger pinch starts: scale the window under the fingers (fallback: gaze / focused window).
    func pinchBegan(screenPoint: CGPoint) {
        if let r = ray(through: screenPoint), let hit = windows.nearestHit(r) {
            pinchWindowID = hit.windowID
            windows.focus(hit.windowID)
        } else {
            pinchWindowID = windows.gazeWindowID ?? windows.focusedID
        }
        haptics.play(.pinchDown)
    }

    func touchPinch(delta: CGFloat) {
        guard let id = pinchWindowID ?? windows.gazeWindowID ?? windows.focusedID else { return }
        windows.scale(id, by: Float(delta.clamped(to: 0.8...1.25)), haptic: false)
    }

    func pinchEnded() {
        guard let id = pinchWindowID else { return }
        pinchWindowID = nil
        haptics.play(.snap)
        if let w = windows.window(id) { windows.onWindowSettled?(w) }
        scheduleLayoutSave()
    }

    /// Double-tap on a window's grab pill toggles the curved cinema screen (taps on the page stay page taps).
    func touchDoubleTap(screenPoint: CGPoint) {
        guard let r = ray(through: screenPoint), let hit = windows.nearestHit(r), hit.region == .grab else { return }
        windows.toggleCinema(hit.windowID, viewer: currentViewer)
    }

    // MARK: App actions

    func open(_ service: WebService) {
        do {
            try windows.openWeb(service, viewer: currentViewer)
        } catch {
            haptics.play(.error)
            announce("Could not open \(service.title): \(error.localizedDescription)")
        }
    }

    func beginPCMirror() {
        ar.pause()
        showQRScanner = true
    }

    func finishScanning(code: String?) {
        showQRScanner = false
        if !glassesActive && !arSuspended { ar.start(restoringSavedMap: false) }
        guard let code else { return }
        if !mirror.connect(qrPayload: code) {
            haptics.play(.error)
            if case .failed(let message) = mirror.state { announce(message) }
        } else {
            announce("Connecting to PC…")
        }
    }

    func arrange() {
        windows.arrangeInArc(viewer: currentViewer)
    }

    // MARK: Spatial Workspaces

    /// Saves the current windows (viewer-relative), world and immersion as a named workspace.
    func saveWorkspace(named name: String? = nil) {
        let entries = windows.workspaceWindows(viewer: currentViewer)
        guard !entries.isEmpty else {
            haptics.play(.error)
            announce("Open some windows first")
            return
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = trimmed.isEmpty ? "Workspace \(workspaces.count + 1) · \(Self.clockFormatter.string(from: Date()))" : trimmed
        let workspace = SpatialWorkspace(id: UUID(), name: title, createdAt: Date(), windows: entries,
                                         environment: environments.current?.rawValue,
                                         immersion: environments.immersionTarget)
        workspaces.insert(workspace, at: 0)
        persistWorkspaces()
        haptics.play(.snap)
        announce("Saved “\(title)”")
    }

    /// One tap: closes everything and brings the workspace back around you (world and immersion included).
    func restoreWorkspace(_ workspace: SpatialWorkspace) {
        let viewer = currentViewer
        let opened = windows.restore(workspace, viewer: viewer)
        if let raw = workspace.environment, let world = ImmersiveEnvironment(rawValue: raw), !vrActive {
            environments.select(world, immersion: workspace.immersion)
        } else if !vrActive {
            restoreLivePassthrough()
        }
        scheduleLayoutSave()
        haptics.play(.windowOpen)
        announce("“\(workspace.name)” — \(opened) window\(opened == 1 ? "" : "s")")
    }

    func deleteWorkspace(_ workspace: SpatialWorkspace) {
        workspaces.removeAll { $0.id == workspace.id }
        persistWorkspaces()
    }

    func renameWorkspace(_ workspace: SpatialWorkspace, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        workspaces[index].name = trimmed
        persistWorkspaces()
    }

    private func persistWorkspaces() {
        let snapshot = workspaces
        Task { try? await WorldMapStore.shared.saveWorkspaces(snapshot) }
    }

    /// "Tidy": every open window side by side on a comfortable arc in front of you, no overlaps.
    func tidyWindows() {
        guard !windows.windows.isEmpty else {
            announce("No windows to arrange")
            return
        }
        windows.tidy(viewer: currentViewer)
        scheduleLayoutSave()
        announce("Windows arranged")
    }

    func saveRoom() {
        Task {
            let ok = await ar.saveWorldMap()
            await windows.saveLayout()
            haptics.play(ok ? .snap : .error)
            if ok { announce("Room and windows saved") } else if let m = ar.statusMessage { announce(m) }
        }
    }

    func resetSpace() {
        Task {
            windows.closeAll()
            await ar.resetSpace()
            announce("Space reset")
        }
    }

    func announce(_ message: String) {
        notifications.insert(AppNotification(text: message, date: Date()), at: 0)
        if notifications.count > 20 { notifications.removeLast(notifications.count - 20) }
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func scheduleLayoutSave() {
        layoutSaveTask?.cancel()
        layoutSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            await self.windows.saveLayout()
        }
    }

    // MARK: Keyboard (hidden by default)

    /// Opens the 3D glass keyboard docked under `window` (focused window by default).
    func presentKeyboard(for window: SpatialWindow?) {
        guard let window = window ?? windows.focusedWindow else {
            announce("Open an app first, then tap a text field")
            return
        }
        if window.content is MirrorWindowContent {
            textInput.present(.pc(mirror), title: "PC")
        } else if let web = window.content as? WebWindowContent {
            textInput.present(.webPage(web), title: web.title)
        }
        haptics.play(.tap)
    }

    /// Keyboard buttons (window capsule, dock): open for that window, or close if it is already open there.
    func toggleKeyboard(for window: SpatialWindow? = nil) {
        let target = window ?? windows.focusedWindow
        if textInput.isVisible, target == nil || keyboardWindow === target {
            textInput.dismiss()
            haptics.play(.snap)
            return
        }
        presentKeyboard(for: target)
    }

    /// Keyboard that collects a URL / search query for the focused browser window.
    func presentAddressKeyboard() {
        guard let web = focusedWebContent else {
            announce("Open a web app first")
            return
        }
        textInput.present(.webAddress(web), title: "Address")
    }

    /// Keyboard for typing a question to the Vision Co-Pilot.
    func presentAssistantKeyboard() {
        textInput.present(.assistant, title: "Ask Co-Pilot")
    }

    // MARK: Device apps & gestures

    /// Opens / closes the visionOS Home View in front of the viewer.
    func toggleHome() {
        panels.home.toggle(viewer: currentViewer)
        haptics.play(.snap)
        audio.playUI(.glassClick, at: currentViewer.position + currentViewer.horizontalForward * 1.2)
    }

    /// Home View: tabs, paging, close, and the icons themselves (apps, worlds, PC mirror).
    private func handleHomeButton(_ button: String) {
        let home = panels.home
        switch button {
        case "tab-apps": home.setTab(.apps)
        case "tab-worlds": home.setTab(.worlds)
        case "page-": home.previousPage()
        case "page+": home.nextPage()
        case "close": home.close()
        default:
            guard let item = home.item(forButton: button) else { return }
            switch item.action {
            case .app(let id):
                if let app = DeviceAppCatalog.app(id: id) { openInGlasses(app) }
            case .world(let raw):
                home.close()
                if let world = ImmersiveEnvironment(rawValue: raw) {
                    environments.select(world)
                    announce("\(world.title) — turn the dial for more or less immersion")
                } else {
                    restoreLivePassthrough()
                    announce("Real room")
                }
            case .pcMirror:
                home.close()
                beginPCMirror()
            }
        }
    }

    func toggleControlCenter() {
        panels.controlCenterPinned.toggle()
        haptics.play(.snap)
        audio.playUI(.glassClick, at: currentViewer.position + currentViewer.forward * 0.6)
    }

    /// Opens an app as an embedded 3D web window inside the current scene (never leaves SpatialOS).
    func openInGlasses(_ app: DeviceApp) {
        do {
            if let service = app.service {
                try windows.openWeb(service, viewer: currentViewer)
            } else if let web = app.webURL, let url = URL(string: web) {
                try windows.openWeb(.browser, url: url, viewer: currentViewer)
            }
            panels.home.close()
            announce("\(app.name) opened")
        } catch {
            haptics.play(.error)
            announce("Could not open \(app.name): \(error.localizedDescription)")
        }
    }

    var focusedWebContent: WebWindowContent? {
        windows.focusedWindow?.content as? WebWindowContent
    }

    /// Service shown in the focused window (dock / library highlight).
    var focusedService: WebService? {
        guard let w = windows.focusedWindow, case .web(let service) = w.kind else { return nil }
        return service
    }

    // MARK: Trackpad

    func trackpadMove(_ delta: CGSize) {
        switch trackpadTarget {
        case .pc:
            mirror.send(.relative(dx: Double(delta.width), dy: Double(delta.height)))
        case .spatial:
            moveGlassesCursor(delta, sensitivity: 1.0)
        case nil:
            break
        }
    }

    func trackpadTap(fingers: Int) {
        switch trackpadTarget {
        case .pc:
            mirror.send(.click(fingers >= 2 ? "right" : "left"))
            haptics.play(.tap)
        case .spatial:
            guard let ray = glasses.controller?.ray(throughNormalized: glassesCursor) else { return }
            if fingers >= 2 {
                if let hit = windows.nearestHit(ray) { windows.focus(hit.windowID); windows.toggleCinema(hit.windowID, viewer: glassesViewer) }
            } else {
                windows.pointerBegan(ray: ray, viewer: glassesViewer, source: .trackpad)
                windows.pointerEnded(ray: ray, viewer: glassesViewer, source: .trackpad)
            }
        case nil:
            break
        }
    }

    func trackpadScroll(_ delta: CGSize) {
        switch trackpadTarget {
        case .pc:
            mirror.send(.scroll(dx: Double(-delta.width) / 8, dy: Double(-delta.height) / 8))
        case .spatial:
            guard let ray = glasses.controller?.ray(throughNormalized: glassesCursor),
                  let hit = windows.nearestHit(ray), let w = windows.window(hit.windowID) else { return }
            w.content.pointerBegan(u: hit.u, v: hit.v)
            w.content.scroll(dx: Float(-delta.width) / 600, dy: Float(-delta.height) / 600)
        case nil:
            break
        }
    }

    func trackpadDragBegan() {
        trackpadDragging = true
        switch trackpadTarget {
        case .pc:
            mirror.send(.button("left", down: true))
        case .spatial:
            guard let ray = glasses.controller?.ray(throughNormalized: glassesCursor) else { return }
            windows.pointerBegan(ray: ray, viewer: glassesViewer, source: .trackpad)
        case nil:
            break
        }
    }

    func trackpadDragMoved(_ delta: CGSize) {
        guard trackpadDragging else { return }
        switch trackpadTarget {
        case .pc:
            mirror.send(.relative(dx: Double(delta.width), dy: Double(delta.height)))
        case .spatial:
            moveGlassesCursor(delta, sensitivity: 1.0)
            if let ray = glasses.controller?.ray(throughNormalized: glassesCursor) {
                windows.pointerMoved(ray: ray, viewer: glassesViewer, source: .trackpad)
            }
        case nil:
            break
        }
    }

    func trackpadDragEnded() {
        guard trackpadDragging else { return }
        trackpadDragging = false
        switch trackpadTarget {
        case .pc:
            mirror.send(.button("left", down: false))
        case .spatial:
            windows.pointerEnded(ray: glasses.controller?.ray(throughNormalized: glassesCursor), viewer: glassesViewer, source: .trackpad)
        case nil:
            break
        }
    }

    func trackpadPinch(_ delta: CGFloat) {
        guard trackpadTarget == .spatial, let id = windows.gazeWindowID ?? windows.focusedID else { return }
        windows.scale(id, by: Float(delta), haptic: false)
    }

    private func moveGlassesCursor(_ delta: CGSize, sensitivity: CGFloat) {
        let size = UIScreen.main.bounds.size
        glassesCursor.x = (glassesCursor.x + delta.width / max(size.width, 1) * 1.6 * sensitivity).clamped(to: 0...1)
        glassesCursor.y = (glassesCursor.y + delta.height / max(size.height, 1) * 1.6 * sensitivity).clamped(to: 0...1)
    }

    // MARK: Glasses mode

    private func enterGlassesMode(_ controller: ExternalDisplayController) {
        glassesViewer = ViewerPose(transform: ar.cameraTransform)
        controller.updateViewer(glassesViewer)
        controller.onBindingsChanged = { [weak self] bindings in
            guard let self else { return }
            self.windows.bindings = [self.primaryBinding] + bindings
        }
        windows.bindings = [primaryBinding] + controller.bindings
        glassesActive = true
        hands.isEnabled = false
        glassesCursor = CGPoint(x: 0.5, y: 0.5)
        trackpadTarget = mirror.isActive ? .pc : .spatial
        updatePowerPolicy()                          // releases the gyroscope pose if a world had paused ARKit
        ar.pause()                                   // glasses view is virtual-only: stop camera + SLAM
        let screen = UIScreen.main
        savedBrightness = screen.brightness
        screen.brightness = 0.04
        UIApplication.shared.isIdleTimerDisabled = true
        windows.arrangeInArc(viewer: glassesViewer)
        haptics.play(.windowOpen)
        announce("\(glasses.displayName) connected — phone is now a trackpad")
    }

    private func exitGlassesMode() {
        glassesActive = false
        windows.bindings = vrActive ? (vr.controller?.bindings ?? [primaryBinding]) : [primaryBinding]
        hands.isEnabled = !vrActive
        trackpadTarget = nil
        if let b = savedBrightness { UIScreen.main.brightness = b }
        savedBrightness = nil
        UIApplication.shared.isIdleTimerDisabled = vrActive
        updatePowerPolicy()
        if !arSuspended { ar.start(restoringSavedMap: false) }
        announce("Glasses disconnected")
    }

    /// Re-centers the glasses view on the current phone heading and re-arranges the windows in front.
    func recenterGlasses() {
        guard glassesActive else { return }
        glassesViewer = ViewerPose(transform: glassesViewer.transform)
        glasses.controller?.updateViewer(glassesViewer)
        windows.arrangeInArc(viewer: glassesViewer)
    }

    /// Lets the user rotate the virtual head (trackpad mode has no head tracking).
    func turnGlassesView(byDegrees degrees: Float) {
        guard glassesActive else { return }
        let rotation = simd_quatf(angle: degrees * .pi / 180, axis: SIMD3<Float>(0, 1, 0))
        var t = glassesViewer.transform
        let pos = t.translation
        let newForward = rotation.act(glassesViewer.horizontalForward)
        t = simd_float4x4(translation: pos, rotation: yawFacing(-newForward))
        glassesViewer = ViewerPose(transform: t)
        glasses.controller?.updateViewer(glassesViewer)
    }

    func exitTrackpad() {
        trackpadTarget = nil
    }
}

struct AppNotification: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let date: Date
}
