@preconcurrency import ARKit
@preconcurrency import AVFoundation
import ImageIO
import Observation
import PhotosUI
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

    /// ARKit world tracking exists on this device. False in the iOS Simulator (CI screenshots) and on hardware
    /// without it: there is no camera room to show, so SpatialOS opens a 360° world on the gyro / fixed camera
    /// path instead of a black camera backdrop, and never asks for the camera.
    static let worldTrackingAvailable = ARWorldTrackingConfiguration.isSupported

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
    /// Full-screen AVFoundation QR scanner — only when no live camera stream is available (see `beginPCMirror`).
    var showQRScanner = false
    /// Looking for the PC's pairing QR code in the live camera frames (Vision), room / VR view stays up.
    private(set) var qrScanning = false
    /// System photo picker for the gallery (handheld).
    var showPhotosPicker = false
    var showSettings = false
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
    /// Back camera for air hands inside the VR headset, where ARKit is paused (see `HandCameraFeed`).
    @ObservationIgnored private let handFeed = HandCameraFeed()
    /// Horizontal field of view of the VR hand camera (degrees), reported with every frame.
    @ObservationIgnored private var vrCameraFOV: Float = 68
    /// The VR hand camera is being released: ARKit must not start before it has been.
    @ObservationIgnored private var cameraHandoffPending = false
    /// Uptime when the Camera Control sliders' capture session was started (0 = never).
    @ObservationIgnored private var cameraControlsStartTime: CFTimeInterval = 0
    /// The sliders' session interrupted ARKit once: it stays off so the live room always wins.
    @ObservationIgnored private var cameraControlsRevoked = false
    @ObservationIgnored private var lastGazeClick: CFTimeInterval = 0
    @ObservationIgnored private let qrDetector = QRCodeDetector()
    @ObservationIgnored private var qrInFlight = false
    @ObservationIgnored private var qrLastSubmit: TimeInterval = 0
    @ObservationIgnored private var qrDeadline: CFTimeInterval = 0
    /// World ray of the air hand in the VR headset this frame (nil when no hand is visible).
    @ObservationIgnored private var vrHandRayNow: Ray?
    /// Hand points from the VR feed are reported in pixels of its sensor image (640×480 normally).
    @ObservationIgnored private var vrHandViewport = CGSize(width: 640, height: 480)
    /// Gaze dwell needed to click a control (keyboard keys are faster, see `updateDwell`).
    static let dwellDuration: Float = 1.2
    /// CoreMotion head pose — runs only while ARKit is suspended (VR, fully immersive worlds). In AR mode the
    /// head pose is ARKit's camera transform alone.
    @ObservationIgnored private let motionHead = MotionHeadTracker()
    /// Volume buttons inside the headset, where no camera session runs (see `VolumeButtonObserver`).
    @ObservationIgnored private let volumeButtons = VolumeButtonObserver()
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
    /// Uptime of the newest VR hand-camera frame (diagnostics strip).
    @ObservationIgnored private var lastVRCameraFrame: TimeInterval = 0
    /// Targets under the VR air-hand ray (volume-button clicks go here while the hand is the cursor).
    @ObservationIgnored private var lastHandPanelHit: PanelHit?
    @ObservationIgnored private var lastHandWindowHit: WindowHit?
    /// Last time the camera saw a hand. The gaze reticle stays hidden until the hand has been gone for
    /// `gazeReturnDelay`, so exactly one cursor is on screen (and in each VR eye) at any time.
    @ObservationIgnored private var lastHandSeen: CFTimeInterval = -.greatestFiniteMagnitude
    static let gazeReturnDelay: CFTimeInterval = 0.8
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
                self.hands.submit(frame: frame, viewportSize: view.bounds.size, orientation: self.interfaceOrientation)
                if self.qrScanning {
                    self.scanForQR(UncheckedBox(frame.capturedImage), timestamp: frame.timestamp,
                                   orientation: HandVisionWorker.imageOrientation(for: self.interfaceOrientation))
                }
            }
        }
        ar.onCameraLive = { [weak self] in
            guard let self, !self.cameraControlsStarted, !self.cameraControlsRevoked else { return }
            self.cameraControlsStarted = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !self.cameraControlsRevoked else { return }
                self.cameraControlsStartTime = CACurrentMediaTime()
                self.cameraControl.configureControls(depth: 1.6, immersionIndex: 0)
            }
        }
        ar.onInterrupted = { [weak self] in self?.cameraInterrupted() }
        ar.onReadyToRestoreLayout = { [weak self] in
            guard let self else { return }
            Task { await self.windows.restoreLayout(viewer: self.currentViewer) }
        }

        // Air pinch is its own pointer stream (`.hand`), independent of fingers on the screen (`.touch`).
        hands.onPinchBegan = { [weak self] p in
            guard let self else { return }
            // Silent: the pointer path gives exactly one soft haptic click (no sound, ever).
            self.handPinchPromoted = false
            self.pointerBegan(screenPoint: p, source: .hand)
        }
        hands.onPinchMoved = { [weak self] p in self?.pointerMoved(screenPoint: p, source: .hand) }
        hands.onPinchEnded = { [weak self] p in self?.pointerEnded(screenPoint: p, cancelled: false, source: .hand) }
        hands.onPinchCancelled = { [weak self] p in self?.pointerEnded(screenPoint: p, cancelled: true, source: .hand) }
        hands.onPalmFlip = { [weak self] in self?.toggleQuickCapsule() }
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
        windows.onRequestVoiceSearch = { [weak self] window in
            guard let self, let web = window.content as? WebWindowContent else { return }
            self.textInput.startVoiceSearch(web, title: web.title)
        }
        windows.onRequestAddress = { [weak self] window in
            guard let self, let web = window.content as? WebWindowContent else { return }
            self.textInput.present(.webAddress(web), title: web.title)
        }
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
        // Same gaze click from the volume buttons when the camera is off in VR (no capture session to receive
        // the capture-interaction events). Independent of hand tracking and of touch.
        volumeButtons.onPress = { [weak self] _ in
            guard let self, self.vrActive else { return }
            self.clickAtGaze()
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
        // Always launch into the live room: AR camera mode, camera-feed background, 0 % immersion. Without
        // ARKit world tracking (Simulator) the view starts non-AR and `showWorldWithoutCamera` opens a world.
        if Self.worldTrackingAvailable {
            view.cameraMode = .ar
            view.environment.background = .cameraFeed()
        } else {
            view.cameraMode = .nonAR
            view.environment.background = .color(.black)
        }
        view.renderOptions.insert(.disableMotionBlur)
        view.renderOptions.insert(.disableDepthOfField)
        if Self.worldTrackingAvailable {
            view.environment.sceneUnderstanding.options = [.occlusion, .receivesLighting]
        }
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
        // Launch state: the live camera feed only — 0 % immersion, no 360° world, no grey backdrop.
        environments.resetToPassthrough()
        if Self.worldTrackingAvailable {
            // The camera starts synchronously, before anything else is loaded (the saved room map follows in
            // the background and relocalizes the session when it arrives).
            startCameraWhenAuthorized()
        } else {
            showWorldWithoutCamera()
        }
        Task { [weak self] in
            let saved = await WorldMapStore.shared.loadWorkspaces()
            self?.workspaces = saved
        }
        driver.onTick = { [weak self] link in self?.tick(link) }
        driver.start()
        // CI simulator screenshots only (`-SOSCapture <scene>` launch argument); a no-op otherwise.
        ScreenshotDirector.shared.runIfRequested(model: self)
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

    /// No ARKit world tracking (Simulator): a full 360° world on the gyro / fixed non-AR camera, never a black
    /// camera backdrop. ARKit is not run and the camera is never requested.
    private func showWorldWithoutCamera() {
        if environments.current == nil { environments.select(.lake) }
        environments.setImmersion(1)
        updatePowerPolicy()
        if !arSuspended {
            arSuspended = true
            motionHead.start(from: matrix_identity_float4x4)
            setPrimaryViewGyroscopic(true)
        }
    }

    /// One line for the top-left diagnostics strip: camera, hand tracking and VR state.
    var diagnosticsText: String {
        let uptime = ProcessInfo.processInfo.systemUptime
        let cam: String
        if cameraAccessDenied || ar.cameraDenied {
            cam = "denied"
        } else if vrActive {
            cam = uptime - lastVRCameraFrame < 1 ? "hand 15fps" : "off"
        } else if !Self.worldTrackingAvailable {
            cam = "none"
        } else if arSuspended {
            cam = "off (world)"
        } else {
            cam = uptime - ar.lastFrameUptime < 1 ? "live" : "starting"
        }
        let hand = !hands.isEnabled ? "off" : (hands.handVisible ? "seen" : "–")
        return "Cam: \(cam) | Hand: \(hand) | VR: \(vrActive ? "on" : "off")"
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
            if vrActive { handFeed.stop {} }
            Task {
                await ar.saveWorldMap()
                await windows.saveLayout()
            }
        case .active:
            audio.start()
            guard started else { return }
            // Gyro only while ARKit is off: continue the head from where it was (same heading).
            if arSuspended { motionHead.start(from: motionHead.pose) }
            if vrActive { startVRHandFeed() }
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
        return ViewerPose(transform: ar.cameraTransform)
    }

    /// Interface orientation of the app's window scene (portrait, or landscape-right inside a headset). Read from
    /// the scene itself, so it stays correct while the VR view covers the AR view.
    private var interfaceOrientation: UIInterfaceOrientation {
        let scene = arView?.window?.windowScene
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.session.role == .windowApplication }
        let orientation = scene?.interfaceOrientation ?? .unknown
        if orientation == .unknown { return vrActive ? .landscapeRight : .portrait }
        return orientation
    }

    /// Re-centres the gyro head in front of the user (VR / fully immersive worlds): yaw only, pitch and roll
    /// untouched. In AR mode ARKit owns the pose, so there is nothing to recenter.
    func recenterHead() {
        guard arSuspended else { return }
        motionHead.recenter()
        haptics.play(.snap)
    }

    /// The head pose comes from CoreMotion (ARKit is off: VR headset or a fully immersive world).
    var isGyroHeadTracking: Bool { arSuspended }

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
        let wantSuspended = !glassesActive && (vrActive || fullWorld || !Self.worldTrackingAvailable)
        if wantSuspended && !arSuspended {
            // Continue from ARKit's head pose (same position and heading).
            let from = ar.cameraTransform
            arSuspended = true
            motionHead.start(from: from)
            motionHead.update(interface: interfaceOrientation)
            ar.pause()
            hands.reset()
            setPrimaryViewGyroscopic(true)
        } else if !wantSuspended && arSuspended && !cameraHandoffPending {
            arSuspended = false
            motionHead.stop()                    // ARKit owns the head pose again (it fuses the gyro itself)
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
        guard Self.worldTrackingAvailable else {
            showWorldWithoutCamera()             // no camera room on this device: back to the 360° world
            return
        }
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
            primaryCamera.transform = Transform(matrix: motionHead.pose)
            primaryCameraAnchor.isEnabled = true
            view.cameraMode = .nonAR
            view.environment.background = .color(.black)
        } else {
            guard Self.worldTrackingAvailable else { return }   // no AR camera to return to (Simulator)
            primaryCameraAnchor.isEnabled = false
            if view.cameraMode != .ar { view.cameraMode = .ar }
            view.environment.background = .cameraFeed()
        }
    }

    /// Instant click at the current gaze target (volume buttons in VR).
    private func clickAtGaze() {
        // One press may reach both the capture interaction and the volume observer: click once.
        let now = CACurrentMediaTime()
        guard now - lastGazeClick > 0.25 else { return }
        lastGazeClick = now
        haptics.softClick()
        // While the air hand is the cursor (gaze reticle hidden), the click goes where the hand points.
        let handIsCursor = vrActive && handCursorOwnsPointer && (lastHandPanelHit != nil || lastHandWindowHit != nil)
        let panelTarget = handIsCursor ? lastHandPanelHit : lastPanelHit
        let windowTarget = handIsCursor ? (lastHandPanelHit == nil ? lastHandWindowHit : nil) : lastWindowHit
        if let ph = panelTarget, let button = ph.button {
            handlePanelButton(panel: ph.panel.id, button: button.id)
        } else if let wh = windowTarget, let w = windows.window(wh.windowID) {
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
        if qrScanning, now > qrDeadline {
            cancelQRScan()
            announce("No QR code found — run spatialos-host on your PC and try again")
        }
        updateTrackingFreeze()
        updatePowerPolicy()
        // Camera watchdog: ARKit should be streaming but no frame arrived → run it again.
        if !arSuspended, !glassesActive, !showQRScanner,
           ar.restartIfStalled(now: ProcessInfo.processInfo.systemUptime) {
            setPrimaryViewGyroscopic(false)
        }
        // Live passthrough guard: whenever ARKit owns the head pose the phone view is the camera feed itself
        // (AR camera mode + `.cameraFeed()` background) — never a black non-AR backdrop.
        if !arSuspended, !glassesActive, let view = arView, view.cameraMode != .ar {
            setPrimaryViewGyroscopic(false)
        }
        // ARKit running → its camera pose is the head (no CoreMotion on top). ARKit off → the newest CoreMotion
        // attitude, read every tick (120 Hz), already in the render camera's screen orientation.
        if arSuspended {
            motionHead.update(interface: interfaceOrientation)
            primaryCamera.transform = Transform(matrix: motionHead.pose)
        }
        let viewer = currentViewer
        let target = RoomLighting(intensityLumens: ar.ambientIntensity, kelvin: ar.colorTemperature)
        let k = smoothingFactor(rate: 2, dt: dt)
        smoothedLighting = RoomLighting(ambient: lerp(smoothedLighting.ambient, target.ambient, k),
                                        warmth: lerp(smoothedLighting.warmth, target.warmth, k))
        // Worlds tint the window glass with their own ambient light.
        let world = environments.lightingInfluence
        let lighting = RoomLighting(ambient: lerp(smoothedLighting.ambient, world.ambient, world.weight),
                                    warmth: lerp(smoothedLighting.warmth, world.warmth, world.weight))

        if hands.handVisible { lastHandSeen = now }
        let ray = hoverRay(viewer: viewer, dt: dt)
        let envState = environments.update(dt: dt, now: now, viewer: viewer.position, viewerForward: viewer.forward,
                                           pointerRay: ray)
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
        panels.home.plateHighlight = (panelWins && panelHit?.panel === panels.home.plate) ? panelHit?.button?.id : nil
        panels.quickHighlight = (panelWins && panelHit?.panel === panels.quick) ? panelHit?.button?.id : nil
        if homeOpen != panels.home.isOpen { homeOpen = panels.home.isOpen }
        if panels.home.isOpen { updateLauncherContent(now: now) }
        let dwell = updateDwell(dt: dt, now: now, panelHit: panelWins ? panelHit : nil, windowHit: windowHit)

        // 3D air cursor: a ring in space along the hand ray (on the window / panel it points at, else 1 m
        // out), tightening into a glowing ring while pinching. In the VR headset it is a second ring next to
        // the head-gaze reticle, drawn into both eyes.
        // Single active cursor: a visible hand hides the gaze reticle at once; it returns 0.8 s after the hand
        // left. Handheld, the hand's cursor is the 2D fingertip ring (`HandCursorOverlay`); in the VR headset
        // it is the 3D hand ring drawn into both eyes.
        handPinchVisual += ((hands.isPinching || hands.isTwoHand ? 1 : 0) - handPinchVisual) * smoothingFactor(rate: 18, dt: dt)
        if hands.handVisible { haptics.prepareClick() }
        vrHandRayNow = nil
        lastHandPanelHit = nil
        lastHandWindowHit = nil
        var vrHandPoint: SIMD3<Float>?
        if vrActive, hands.handVisible, let c = hands.cursor, let handRay = vrHandRay(c) {
            vrHandRayNow = handRay
            let windowDistance = windows.nearestHit(handRay)
            if let ph = panels.hit(handRay), ph.distance <= (windowDistance?.distance ?? .greatestFiniteMagnitude) {
                vrHandPoint = ph.point
                lastHandPanelHit = ph
            } else if let wh = windowDistance {
                vrHandPoint = wh.point
                lastHandWindowHit = wh
            } else {
                vrHandPoint = handRay.point(at: 1.2)
            }
        }
        updatePinchHold(ray: vrHandRayNow ?? ray, viewer: viewer)

        windows.tick(dt: dt, now: now, viewer: viewer, gazeRay: ray, lighting: lighting,
                     panels: panels.all, environment: envState, dwell: dwell,
                     reticleScale: vrActive ? 1.5 : 1, reticleOverride: panelWins ? panelHit?.point : nil,
                     reticleFallbackDistance: vrActive ? 1.6 : nil,
                     showGazeReticle: !handCursorOwnsPointer,
                     handCursorPoint: vrHandPoint, handCursorPinch: handPinchVisual)
        if vrActive { vr.setViewer(viewer) }
    }

    /// Air pinch held still on a page for `pinchHoldToGrab` seconds picks the window up (then the hand moves
    /// it, spring-damped); a quick pinch stays a click and a moving pinch stays a scroll.
    private func updatePinchHold(ray: Ray, viewer: ViewerPose) {
        guard hands.isPinching, !hands.isTwoHand, !handPinchPromoted, !hands.pinchDragEngaged,
              windows.isOnContent(.hand),
              ProcessInfo.processInfo.systemUptime - hands.pinchStartTime >= Self.pinchHoldToGrab else { return }
        handPinchPromoted = true
        windows.promoteToDrag(source: .hand, ray: ray, viewer: viewer)
    }

    // MARK: Panels, dwell click, VR

    private var panelInteractionEnabled: Bool {
        vrActive || glassesActive || panels.all.contains { $0.opacity > 0.3 }
    }

    /// Dwell click: always in VR; elsewhere only as the automatic fallback while no hand is visible.
    private var dwellEnabled: Bool {
        if handCursorOwnsPointer { return false }      // no dwell clicks without a visible gaze reticle
        return vrActive || (dwellFallback && hands.isEnabled && !glassesActive)
    }

    /// A hand is visible now, or was within the last `gazeReturnDelay` seconds: the hand is the only cursor.
    private var handCursorOwnsPointer: Bool {
        guard !glassesActive else { return false }
        return hands.handVisible || CACurrentMediaTime() - lastHandSeen < Self.gazeReturnDelay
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
        let quick = QuickCapsuleState(time: cc.time, batteryPercent: cc.batteryPercent, charging: cc.charging,
                                      immersionPercent: cc.immersionPercent, vrActive: vrActive)
        return PanelContentState(
            controlCenter: cc,
            calibration: CalibrationState(ipdMillimeters: vr.ipdMillimeters, lensStrength: vr.lensStrength),
            answer: answer,
            controlCenterEnabled: vrActive || glassesActive,
            keyboard: keyboard,
            keyboardPlacement: placement,
            quick: quick)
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
            haptics.softClick()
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
        case ("control-center", "home"):
            // Gyro mode (VR / immersive world): yaw-only recenter first, then lay the windows out in front.
            recenterHead()
            tidyWindows()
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
            if qrScanning { cancelQRScan() }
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
        case ("quick", "quick-imm-"):
            environments.nudgeImmersion(by: -0.1)
            panels.keepQuickOpen(now: CACurrentMediaTime())
        case ("quick", "quick-imm+"):
            environments.nudgeImmersion(by: 0.1)
            panels.keepQuickOpen(now: CACurrentMediaTime())
        case ("quick", "quick-vr"):
            panels.hideQuick()
            if vrActive { exitVR() } else { enterVR() }
        case ("quick", "quick-home"):
            panels.hideQuick()
            if !panels.home.isOpen { toggleHome() }
        case ("quick", "quick-close"):
            panels.hideQuick()
        default: break
        }
    }

    /// LiDAR occlusion would hide the 360° world behind real walls, so it is lifted while immersed.
    private func updateOcclusion(immersion: Float) {
        let want = immersion < 0.3
        guard Self.worldTrackingAvailable, want != occlusionEnabled, let view = arView else { return }
        occlusionEnabled = want
        view.environment.sceneUnderstanding.options = want ? [.occlusion, .receivesLighting] : [.receivesLighting]
    }

    /// Phone-in-headset mode. ARKit (camera tracking + LiDAR) is switched off and the head pose comes from the
    /// gyroscope (`MotionHeadTracker`); a 360° world is the backdrop, the phone's own AR view stops drawing the
    /// scene, and both eyes get an "Exit VR" button. A small 15 fps back-camera feed keeps air-hand tracking
    /// alive inside the headset (pinch to click, hand ring + gaze reticle in both eyes). A two-finger tap, the
    /// dock's Exit item or the control center's power button leave.
    func enterVR() {
        guard !vrActive, !glassesActive else { return }
        hands.reset()
        orientationMask = .landscapeRight
        VRModeController.requestOrientation(landscape: true)

        vrActive = true
        windows.headMounted = true
        updatePowerPolicy()                          // ARKit off → gyroscope head pose from here on
        let controller = vr.start()
        controller.onBindingsChanged = { [weak self] bindings in
            self?.windows.bindings = bindings
        }
        controller.onExitRequested = { [weak self] in self?.exitVR() }
        controller.updateViewer(currentViewer)
        primaryBinding.root.isEnabled = false        // the hidden phone view renders nothing while in VR

        if environments.current == nil { environments.select(.lake) }
        environments.setImmersion(1)

        UIApplication.shared.isIdleTimerDisabled = true
        panels.showCalibration(until: CACurrentMediaTime() + 14)
        windows.arrangeInArc(viewer: currentViewer)
        cameraControl.install(on: controller.view)
        volumeButtons.start(in: controller.view)
        // ARKit has just been paused; the hand camera starts once it has let go of the camera.
        startVRHandFeed()
        haptics.play(.windowOpen)
        announce("VR — pinch in the air, stare 1.2 s or press a volume button to click · two-finger tap to leave")
    }

    func exitVR() {
        guard vrActive else { return }
        vrActive = false
        windows.headMounted = false
        volumeButtons.stop()
        vr.stop()
        windows.bindings = [primaryBinding]
        primaryBinding.root.isEnabled = true
        orientationMask = .portrait
        VRModeController.requestOrientation(landscape: false)
        hands.reset()
        UIApplication.shared.isIdleTimerDisabled = glassesActive
        panels.hideCalibration()
        panels.controlCenterPinned = false
        dwellTarget = nil

        // Always back to the live camera: immersion 0 % at once, then ARKit re-run — but only after the VR
        // hand camera has released the camera, so the two capture clients never race (no stalled backdrop).
        environments.resetToPassthrough()
        cameraHandoffPending = true
        handFeed.stop { [weak self] in
            guard let self else { return }
            self.cameraHandoffPending = false
            guard !self.vrActive else { return }
            self.restoreLivePassthrough()
        }
        haptics.play(.snap)
        announce("VR mode off — live camera")
    }

    // MARK: VR air hands (ARKit paused)

    private func startVRHandFeed() {
        guard vrActive else { return }
        handFeed.start(after: 0.35) { [weak self] frame in
            Task { @MainActor in self?.handleVRCameraFrame(frame) }
        }
    }

    /// One 15 fps back-camera frame inside the headset → Vision hand pose (off the main thread).
    private func handleVRCameraFrame(_ frame: HandCameraFeed.Frame) {
        guard vrActive else { return }
        lastVRCameraFrame = ProcessInfo.processInfo.systemUptime
        vrCameraFOV = frame.horizontalFOV
        if frame.width > 0, frame.height > 0 { vrHandViewport = CGSize(width: frame.width, height: frame.height) }
        hands.submit(pixelBuffer: frame.buffer, timestamp: frame.timestamp, orientation: interfaceOrientation,
                     viewport: vrHandViewport)
        if qrScanning {
            scanForQR(frame.buffer, timestamp: frame.timestamp,
                      orientation: HandVisionWorker.imageOrientation(for: interfaceOrientation))
        }
    }

    /// World ray from the head through the air hand seen by the back camera (VR headset, landscape-right).
    ///
    /// Hand points arrive in the upright sensor image (x right, y down, normalized by its size). In
    /// landscape-right that image is upright on screen: image right = render-camera +X, image up = render-camera
    /// +Y, and the back camera looks along the camera's −Z. With the camera's horizontal field of view h and the
    /// image aspect H/W (¾ for 640×480):
    ///     local = ((2x − 1)·tan(h/2), (1 − 2y)·tan(h/2)·H/W, −1),   world = R_head · local
    /// where R_head is the gyro head pose (`MotionHeadTracker`, already in render-camera axes). Checks:
    ///  • hand in the image centre → local (0, 0, −1) → straight ahead along the head's forward;
    ///  • hand at the top edge (y = 0) → +Y → above the gaze point, toward the screen's up;
    ///  • hand at the right edge (x = 1) → +X → to the right of the gaze point.
    private func vrHandRay(_ point: CGPoint) -> Ray? {
        guard vrActive, interfaceOrientation == .landscapeRight else { return nil }
        let viewport = vrHandViewport
        let x = Float(point.x / viewport.width), y = Float(point.y / viewport.height)
        let tanH = tanf(vrCameraFOV.clamped(to: 30...120) * .pi / 360)
        let tanV = tanH * Float(viewport.height / viewport.width)
        let local = SIMD3<Float>((2 * x - 1) * tanH, (1 - 2 * y) * tanV, -1)
        let pose = currentViewer.transform
        let rotation = simd_normalize(simd_quatf(pose))
        return Ray(origin: pose.translation, direction: rotation.act(local))
    }

    /// The Camera Control sliders publish through their own (input-less) capture session. If ARKit loses the
    /// camera within a few seconds of that session starting, that session is the cause: stop it for good and
    /// give the camera straight back to ARKit (the sliders are a convenience; the live room is not).
    private func cameraInterrupted() {
        guard cameraControlsStartTime > 0, !cameraControlsRevoked,
              CACurrentMediaTime() - cameraControlsStartTime < 8 else { return }
        cameraControlsRevoked = true
        cameraControl.stopControls()
        guard !arSuspended, !glassesActive, !vrActive, !showQRScanner else { return }
        ar.start(restoringSavedMap: false)
        setPrimaryViewGyroscopic(false)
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
            if let g = smoothedGaze { return g }
        }
        smoothedGaze = nil
        return Ray(origin: viewer.position, direction: viewer.forward)
    }

    private func ray(through point: CGPoint) -> Ray? {
        guard let r = arView?.ray(through: point) else { return nil }
        return Ray(origin: r.origin, direction: r.direction)
    }

    // MARK: Pointer input (touch + air pinch) — 3D raycast → window / panel / page

    /// Ray for a pointer event: air-hand points in the VR headset come from the hand camera (no AR view to
    /// raycast through); everything else is a point on the phone's AR view.
    private func pointerRay(_ point: CGPoint, source: PointerSource) -> Ray? {
        if source == .hand, vrActive { return vrHandRay(point) }
        return ray(through: point)
    }

    /// Touch (`.touch`) and air pinch (`.hand`) run as independent pointer streams, so both work at once.
    func pointerBegan(screenPoint: CGPoint, source: PointerSource = .touch) {
        guard let r = pointerRay(screenPoint, source: source) else { return }
        pointerBegan(ray: r, source: source)
    }

    /// Ray-based core shared by touch, air pinch (AR and VR) and the trackpad: a panel button under the ray
    /// fires at once; otherwise the window manager takes it. Exactly one soft haptic click per press.
    func pointerBegan(ray r: Ray, source: PointerSource) {
        if panelInteractionEnabled, let ph = panels.hit(r), let button = ph.button,
           ph.distance <= (windows.nearestHit(r)?.distance ?? .greatestFiniteMagnitude) {
            haptics.softClick()
            handlePanelButton(panel: ph.panel.id, button: button.id)
            return
        }
        let hitWindow = windows.pointerBegan(ray: r, viewer: currentViewer, source: source)
        // An air pinch always clicks, even in empty space (the window manager clicks when it hits a window).
        if !hitWindow, source == .hand { haptics.softClick() }
    }

    func pointerMoved(screenPoint: CGPoint, source: PointerSource = .touch) {
        guard let r = pointerRay(screenPoint, source: source) else { return }
        windows.pointerMoved(ray: r, viewer: currentViewer, source: source)
    }

    func pointerEnded(screenPoint: CGPoint, cancelled: Bool, source: PointerSource = .touch) {
        windows.pointerEnded(ray: pointerRay(screenPoint, source: source), viewer: currentViewer,
                             cancelled: cancelled, source: source)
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

    /// PC mirror pairing: the QR code is found in the live camera frames with Vision (the room / VR view stays
    /// up, ARKit keeps running). Only when no camera stream exists (USB-C glasses, camera off) does the
    /// full-screen AVFoundation scanner take over the camera.
    func beginPCMirror() {
        if vrActive || (ar.isRunning && !glassesActive && !arSuspended) {
            qrScanning = true
            qrLastSubmit = 0
            qrDeadline = CACurrentMediaTime() + 60
            announce("وجّه الكاميرا نحو رمز QR على شاشة الكمبيوتر")
            if vrActive {
                // No 2D overlay inside the headset: the glass card in front of you is the cue (✕ cancels).
                answerState = AnswerCardState(question: "", answer: "وجّه رأسك نحو رمز QR على شاشة الكمبيوتر — يبحث SpatialOS عنه الآن",
                                              cloud: false, speaking: false, arabic: true)
                panels.showAnswer(until: qrDeadline)
            }
        } else {
            ar.pause()
            showQRScanner = true
        }
    }

    func cancelQRScan() {
        qrScanning = false
        if vrActive { panels.hideAnswer() }
    }

    /// One QR pass every 0.2 s on the detector's queue (never more than one in flight).
    private func scanForQR(_ buffer: UncheckedBox<CVPixelBuffer>, timestamp: TimeInterval,
                           orientation: CGImagePropertyOrientation) {
        guard qrScanning, !qrInFlight, timestamp - qrLastSubmit >= 0.2 || timestamp < qrLastSubmit else { return }
        qrLastSubmit = timestamp
        qrInFlight = true
        qrDetector.detect(buffer, orientation: orientation) { [weak self] payload in
            Task { @MainActor in
                guard let self else { return }
                self.qrInFlight = false
                guard self.qrScanning, let payload else { return }
                self.cancelQRScan()
                self.haptics.play(.windowOpen)
                self.connectMirror(code: payload)
            }
        }
    }

    /// Result of the full-screen fallback scanner.
    func finishScanning(code: String?) {
        showQRScanner = false
        if !glassesActive && !arSuspended { ar.start(restoringSavedMap: false) }
        guard let code else { return }
        connectMirror(code: code)
    }

    private func connectMirror(code: String) {
        if !mirror.connect(qrPayload: code) {
            haptics.play(.error)
            if case .failed(let message) = mirror.state { announce(message) }
        } else {
            announce("Connecting to PC…")
        }
    }

    // MARK: Gallery

    /// "المعرض": handheld → the system PhotosPicker (pick a photo or video); inside the headset (no picker can be
    /// used there) → the in-window photo library grid. Either way the result plays on the giant curved screen.
    func openGallery() {
        if vrActive || glassesActive {
            withMediaWindow { $0.showLibrary() }
        } else {
            showPhotosPicker = true
        }
    }

    /// A photo or video chosen in the system picker.
    func openPicked(_ item: PhotosPickerItem) {
        Task { @MainActor [weak self] in
            if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                self?.withMediaWindow { $0.openPicked(movie: movie.url) }
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                self?.withMediaWindow { $0.openPicked(imageData: data) }
            } else {
                self?.haptics.play(.error)
                self?.announce("تعذّر فتح العنصر")
            }
        }
    }

    /// The gallery window (created on first use), always shown as the giant curved cinema screen.
    private func withMediaWindow(_ body: (MediaWindowContent) -> Void) {
        let viewer = currentViewer
        if let existing = windows.windows.first(where: { $0.kind == .media }),
           let media = existing.content as? MediaWindowContent {
            if existing.isMinimized { windows.restoreWindow(existing.id, viewer: viewer) }
            windows.focus(existing.id)
            body(media)
            if !existing.isCinema { windows.toggleCinema(existing.id, viewer: viewer) }
            return
        }
        do {
            let media = try MediaWindowContent()
            let window = windows.openMedia(content: media, viewer: viewer)
            body(media)
            windows.toggleCinema(window.id, viewer: viewer)
        } catch {
            haptics.play(.error)
            announce("Could not open the gallery: \(error.localizedDescription)")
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

    /// Opens / closes the launcher in front of the viewer, centred on the comfortable eye line.
    func toggleHome() {
        if panels.home.isOpen {
            panels.home.close()
        } else {
            let viewer = currentViewer
            panels.home.open(viewer: viewer,
                             centerY: windows.eyeLineY(viewerY: viewer.position.y, distance: HomeLayout.distance))
            updateLauncherContent(now: 0)
        }
        haptics.play(.snap)
    }

    @ObservationIgnored private var launcherContentTime: CFTimeInterval = -1

    /// Live parts of the launcher: the immersion read-out and the Open Windows tab (windows + workspaces).
    private func updateLauncherContent(now: CFTimeInterval) {
        guard now == 0 || now - launcherContentTime > 0.25 else { return }
        launcherContentTime = now
        let home = panels.home
        home.immersionPercent = Int((environments.immersionTarget * 100).rounded())
        var slots: [HomeItem?] = Array(repeating: nil, count: HomeLayout.slotCount)
        for (index, w) in windows.windows.prefix(HomeLayout.columns).enumerated() { slots[index] = HomeItem.window(w) }
        slots[HomeLayout.columns] = HomeItem.saveWorkspace
        for (index, workspace) in workspaces.prefix(HomeLayout.columns - 1).enumerated() {
            slots[HomeLayout.columns + 1 + index] = HomeItem.workspace(workspace)
        }
        home.setWindowSlots(slots)
    }

    /// Launcher: tabs, bottom buttons, immersion ±, and the icons themselves (apps, gallery, environments,
    /// open windows, workspaces).
    private func handleHomeButton(_ button: String) {
        let home = panels.home
        switch button {
        case "tab-apps": home.setTab(.apps)
        case "tab-worlds": home.setTab(.worlds)
        case "tab-windows":
            home.setTab(.windows)
            updateLauncherContent(now: 0)
        case "arrange":
            // "رتّب قدامي": every window (minimized ones too) on a balanced arc in front of you.
            home.close()
            tidyWindows()
        case "hide": home.close()
        case "imm-":
            environments.nudgeImmersion(by: -0.1)
            updateLauncherContent(now: 0)
        case "imm+":
            environments.nudgeImmersion(by: 0.1)
            updateLauncherContent(now: 0)
        default:
            guard let item = home.item(forButton: button) else { return }
            switch item.action {
            case .app(let service):
                home.close()
                open(service)
            case .gallery:
                home.close()
                openGallery()
            case .pcMirror:
                home.close()
                beginPCMirror()
            case .world(let raw):
                if let world = ImmersiveEnvironment(rawValue: raw) {
                    environments.select(world)
                    announce(world.arabicTitle)
                } else {
                    restoreLivePassthrough()
                    announce("غرفتك — الكاميرا الحية")
                }
                updateLauncherContent(now: 0)
            case .window(let id):
                home.close()
                windows.restoreWindow(id, viewer: currentViewer)
            case .workspace(let id):
                guard let workspace = workspaces.first(where: { $0.id == id }) else { return }
                home.close()
                restoreWorkspace(workspace)
            case .saveWorkspace:
                saveWorkspace()
                updateLauncherContent(now: 0)
            }
        }
    }

    func toggleControlCenter() {
        panels.controlCenterPinned.toggle()
        haptics.play(.snap)
    }

    /// Palm flip (or the dock): the quick capsule with time, battery, immersion and VR mode.
    func toggleQuickCapsule() {
        panels.toggleQuick(now: CACurrentMediaTime())
        haptics.play(.snap)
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
        hands.isEnabled = true
        hands.reset()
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
