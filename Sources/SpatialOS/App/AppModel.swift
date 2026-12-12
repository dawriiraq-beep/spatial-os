@preconcurrency import ARKit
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
    let hands = HandTracker()
    let mirror = MirrorSession()
    let glasses = GlassesManager.shared
    let primaryBinding = SpatialSceneBinding(isPrimary: true)

    // MARK: UI state
    var showQRScanner = false
    var showSettings = false
    var showURLEntry = false
    var keyboardTarget: KeyboardTarget?
    var trackpadTarget: TrackpadTarget?
    var toast: String?
    var framesPerSecond = 0
    var showSceneMesh = false {
        didSet { applyDebugOptions() }
    }
    var gazeEnabled = true {
        didSet { ar.enableFaceGaze = gazeEnabled }
    }
    private(set) var glassesActive = false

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
            guard let self, let view = self.arView else { return }
            self.hands.submit(frame: frame, viewportSize: view.bounds.size)
        }
        ar.onReadyToRestoreLayout = { [weak self] in
            guard let self else { return }
            Task { await self.windows.restoreLayout(viewer: self.currentViewer) }
        }

        hands.onPinchBegan = { [weak self] p in self?.pointerBegan(screenPoint: p) }
        hands.onPinchMoved = { [weak self] p in self?.pointerMoved(screenPoint: p) }
        hands.onPinchEnded = { [weak self] p in self?.pointerEnded(screenPoint: p, cancelled: false) }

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

        windows.onRequestKeyboard = { [weak self] window in self?.presentKeyboard(for: window) }
        windows.onRequestTrackpad = { [weak self] _ in self?.trackpadTarget = .pc }
        windows.onWindowsChanged = { [weak self] in self?.scheduleLayoutSave() }

        glasses.onConnected = { [weak self] controller in self?.enterGlassesMode(controller) }
        glasses.onDisconnected = { [weak self] in self?.exitGlassesMode() }
    }

    // MARK: Attach / start

    func attach(arView view: ARView) {
        arView = view
        view.automaticallyConfigureSession = false
        view.renderOptions.insert(.disableMotionBlur)
        view.renderOptions.insert(.disableDepthOfField)
        view.environment.sceneUnderstanding.options = [.occlusion, .receivesLighting]
        view.environment.lighting.intensityExponent = 0.8
        ar.attach(to: view)
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(primaryBinding.root)
        view.scene.addAnchor(anchor)
        applyDebugOptions()
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        audio.start()
        glasses.startMonitoring()
        ar.enableFaceGaze = gazeEnabled
        Task { await ar.start(restoringSavedMap: true) }
        driver.onTick = { [weak self] link in self?.tick(link) }
        driver.start()
    }

    private func applyDebugOptions() {
        arView?.debugOptions = showSceneMesh ? [.showSceneUnderstanding] : []
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            Task {
                await ar.saveWorldMap()
                await windows.saveLayout()
            }
        case .active:
            audio.start()
        default:
            break
        }
    }

    // MARK: Viewer

    var currentViewer: ViewerPose {
        glassesActive ? glassesViewer : ViewerPose(transform: ar.cameraTransform)
    }

    // MARK: Frame tick (120 Hz)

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

        let viewer = currentViewer
        let target = RoomLighting(intensityLumens: ar.ambientIntensity, kelvin: ar.colorTemperature)
        let k = smoothingFactor(rate: 2, dt: dt)
        smoothedLighting = RoomLighting(ambient: lerp(smoothedLighting.ambient, target.ambient, k),
                                        warmth: lerp(smoothedLighting.warmth, target.warmth, k))
        windows.tick(dt: dt, now: now, viewer: viewer, gazeRay: hoverRay(viewer: viewer, dt: dt), lighting: smoothedLighting)
    }

    /// Ray used for hover focus. Priority: glasses cursor → hand → eye gaze → device centre.
    private func hoverRay(viewer: ViewerPose, dt: Float) -> Ray {
        if glassesActive, let ray = glasses.controller?.ray(throughNormalized: glassesCursor) {
            return ray
        }
        if hands.handVisible, let c = hands.cursor, let ray = ray(through: c) {
            return ray
        }
        if gazeEnabled, let sample = ar.gazeSample,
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

    // MARK: Pointer input (touch + air pinch)

    func pointerBegan(screenPoint: CGPoint) {
        guard let r = ray(through: screenPoint) else { return }
        windows.pointerBegan(ray: r, viewer: currentViewer)
    }

    func pointerMoved(screenPoint: CGPoint) {
        guard let r = ray(through: screenPoint) else { return }
        windows.pointerMoved(ray: r, viewer: currentViewer)
    }

    func pointerEnded(screenPoint: CGPoint, cancelled: Bool) {
        windows.pointerEnded(ray: ray(through: screenPoint), viewer: currentViewer, cancelled: cancelled)
        scheduleLayoutSave()
    }

    func touchPinch(delta: CGFloat) {
        guard let id = windows.gazeWindowID ?? windows.focusedID else { return }
        windows.scale(id, by: Float(delta), haptic: false)
    }

    func touchPush(delta: CGFloat) {
        guard let id = windows.gazeWindowID ?? windows.focusedID else { return }
        windows.nudgeDistance(id, by: Float(delta) * 0.004, viewer: currentViewer, haptic: false)
    }

    func touchDoubleTap(screenPoint: CGPoint) {
        guard let r = ray(through: screenPoint), let hit = windows.nearestHit(r) else { return }
        windows.toggleCinema(hit.windowID, viewer: currentViewer)
    }

    // MARK: Launcher actions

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
        if !glassesActive { Task { await ar.start(restoringSavedMap: false) } }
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

    // MARK: Keyboard

    func presentKeyboard(for window: SpatialWindow?) {
        guard let window = window ?? windows.focusedWindow else { return }
        if window.content is MirrorWindowContent {
            keyboardTarget = KeyboardTarget(
                title: "PC Keyboard",
                sendText: { [weak self] text in self?.mirror.sendText(text) },
                sendKey: { [weak self] code, mods in self?.mirror.sendKey(code, modifiers: mods) })
        } else if let web = window.content as? WebWindowContent {
            keyboardTarget = KeyboardTarget(
                title: web.title,
                sendText: { [weak web] text in web?.insertText(text) },
                sendKey: { [weak web] code, mods in
                    guard mods.isEmpty || mods == ["shift"] else { return }
                    switch code {
                    case "enter": web?.pressKey("Enter")
                    case "backspace": web?.pressKey("Backspace")
                    case "tab": web?.pressKey("Tab")
                    case "escape": web?.pressKey("Escape")
                    case "space": web?.insertText(" ")
                    default: if code.count == 1 { web?.insertText(mods.isEmpty ? code : code.uppercased()) }
                    }
                })
        }
    }

    var focusedWebContent: WebWindowContent? {
        windows.focusedWindow?.content as? WebWindowContent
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
                windows.pointerBegan(ray: ray, viewer: glassesViewer)
                windows.pointerEnded(ray: ray, viewer: glassesViewer)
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
            windows.pointerBegan(ray: ray, viewer: glassesViewer)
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
                windows.pointerMoved(ray: ray, viewer: glassesViewer)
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
            windows.pointerEnded(ray: glasses.controller?.ray(throughNormalized: glassesCursor), viewer: glassesViewer)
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
        windows.bindings = [primaryBinding]
        hands.isEnabled = true
        trackpadTarget = nil
        if let b = savedBrightness { UIScreen.main.brightness = b }
        savedBrightness = nil
        UIApplication.shared.isIdleTimerDisabled = false
        Task { await ar.start(restoringSavedMap: false) }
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
