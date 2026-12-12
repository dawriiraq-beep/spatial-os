import Foundation
import QuartzCore
import RealityKit
import simd

struct PanelHit {
    let panel: SpatialPanel
    let button: PanelButton?
    let distance: Float
    let point: SIMD3<Float>
}

/// Content the coordinator needs each frame to draw / place the floating panels.
struct PanelContentState {
    var controlCenter: ControlCenterState
    var calibration: CalibrationState
    var answer: AnswerCardState?
    var controlCenterEnabled: Bool
    var keyboard: KeyboardArtworkState?
    var launcher: LauncherArtworkState?
}

/// Look-down control center, IPD calibration bar and assistant answer card.
@MainActor
final class PanelCoordinator {
    let controlCenter = SpatialPanel(id: "control-center", size: SIMD2<Float>(0.78, 0.5))
    let calibration = SpatialPanel(id: "calibration", size: SIMD2<Float>(0.9, 0.28))
    let answer = SpatialPanel(id: "answer", size: SIMD2<Float>(0.8, 0.5))

    let keyboard = SpatialPanel(id: "keyboard", size: GlassKeyboardLayout.panelSize,
                                curvedRadius: GlassKeyboardLayout.curvatureRadius)
    let launcher = SpatialPanel(id: "launcher", size: LauncherLayout.panelSize)
    let dock = SpatialPanel(id: "dock", size: SIMD2<Float>(0.96, 0.17))

    var all: [SpatialPanel] { [controlCenter, calibration, answer, keyboard, launcher, dock] }

    /// Set by the app: panels the user asked for explicitly (not look-down / timers).
    var wantsKeyboard = false
    var wantsLauncher = false
    var controlCenterPinned = false

    init() {
        keyboard.minRenderInterval = 0.06
    }

    /// Calibration bar stays visible until this time (or until "Done").
    var calibrationUntil: CFTimeInterval = 0
    var answerUntil: CFTimeInterval = 0

    private var lastKey: [String: String] = [:]
    private var lastRender: [String: CFTimeInterval] = [:]
    private var wasVisible: [String: Bool] = [:]

    func showCalibration(until: CFTimeInterval) { calibrationUntil = until }
    func hideCalibration() { calibrationUntil = 0 }
    func showAnswer(until: CFTimeInterval) { answerUntil = until }
    func hideAnswer() { answerUntil = 0 }

    func update(dt: Float, now: CFTimeInterval, viewer: ViewerPose, state: PanelContentState) {
        let fade = smoothingFactor(rate: 9, dt: dt)
        let forward = simd_normalize(viewer.forward)

        // Control center: appears when the user looks down (pitch below ~30°), with hysteresis.
        let looksDown = state.controlCenterEnabled && (forward.y < (controlCenter.opacity > 0.05 ? -0.42 : -0.50))
        place(controlCenter, visible: looksDown || controlCenterPinned, fade: fade, viewer: viewer) {
            (controlCenterPinned && !looksDown)
                ? viewer.position + viewer.horizontalForward * 0.85 + SIMD3<Float>(0, -0.08, 0)
                : viewer.position + forward * 0.9
        }
        // Dock sits just below the control center; both appear when the head tilts down ~30° and hide again.
        place(dock, visible: looksDown, fade: fade, viewer: viewer) {
            viewer.position + forward * 0.9 + SIMD3<Float>(0, -0.40, 0)
        }
        place(keyboard, visible: wantsKeyboard && state.keyboard != nil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.0 + SIMD3<Float>(0, -0.40, 0)
        }
        place(launcher, visible: wantsLauncher && state.launcher != nil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.25 + SIMD3<Float>(0, -0.02, 0)
        }
        place(calibration, visible: now < calibrationUntil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.05 + SIMD3<Float>(0, -0.10, 0)
        }
        place(answer, visible: state.answer != nil && now < answerUntil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.15 + SIMD3<Float>(0, -0.08, 0)
        }

        // Artwork (re-rendered only when its content changes, at most 5×/s).
        if controlCenter.opacity > 0.02 || looksDown || controlCenterPinned {
            refresh(controlCenter, key: "\(state.controlCenter)", now: now) {
                PanelRenderer.texture(ControlCenterArtwork(state: state.controlCenter)).map {
                    ($0, ControlCenterLayout.buttons())
                }
            }
        }
        if calibration.opacity > 0.02 || now < calibrationUntil {
            refresh(calibration, key: "\(state.calibration)", now: now) {
                PanelRenderer.texture(CalibrationArtwork(state: state.calibration)).map {
                    ($0, CalibrationLayout.buttons())
                }
            }
        }
        if dock.opacity > 0.02 || looksDown {
            refresh(dock, key: "dock", now: now) {
                PanelRenderer.texture(DockArtwork()).map { ($0, DockLayout.buttons()) }
            }
        }
        placeArtworkExtras(now: now, state: state)
        if let a = state.answer, answer.opacity > 0.02 || now < answerUntil {
            refresh(answer, key: "\(a)", now: now) {
                PanelRenderer.texture(AnswerCardArtwork(state: a)).map { ($0, AnswerCardLayout.buttons()) }
            }
        }
    }

    private func placeArtworkExtras(now: CFTimeInterval, state: PanelContentState) {
        if let k = state.keyboard, keyboard.opacity > 0.02 || wantsKeyboard {
            refresh(keyboard, key: "\(k)", now: now) {
                PanelRenderer.texture(GlassKeyboardArtwork(state: k)).map {
                    ($0, GlassKeyboardLayout.buttons(kind: k.kind, shift: k.shift, returnLabel: k.returnLabel))
                }
            }
        }
        if let l = state.launcher, launcher.opacity > 0.02 || wantsLauncher {
            refresh(launcher, key: "\(l)", now: now) {
                PanelRenderer.texture(LauncherArtwork(state: l)).map { ($0, l.buttons) }
            }
        }
    }

    private func place(_ panel: SpatialPanel, visible: Bool, fade: Float, viewer: ViewerPose,
                       anchor: () -> SIMD3<Float>) {
        let was = wasVisible[panel.id] ?? false
        if visible && !was {
            panel.position = anchor()          // latch where it appeared so it stays put in the room
        }
        wasVisible[panel.id] = visible
        panel.orientation = faceRotation(from: panel.position, toward: viewer.position)
        panel.opacity += ((visible ? 1 : 0) - panel.opacity) * fade
        if !visible && panel.opacity < 0.01 { panel.opacity = 0 }
    }

    private func refresh(_ panel: SpatialPanel, key makeKey: @autoclosure () -> String, now: CFTimeInterval,
                         render: () -> (TextureResource, [PanelButton])?) {
        // Throttle first so the key string is not rebuilt every display frame.
        if let last = lastRender[panel.id], now - last < panel.minRenderInterval, panel.resource != nil { return }
        let key = makeKey()
        guard lastKey[panel.id] != key else {
            lastRender[panel.id] = now
            return
        }
        guard let (texture, buttons) = render() else { return }
        lastKey[panel.id] = key
        lastRender[panel.id] = now
        panel.setArtwork(texture, buttons: buttons)
    }

    /// Nearest interactive panel hit by `ray`.
    func hit(_ ray: Ray) -> PanelHit? {
        var best: PanelHit?
        for panel in all {
            guard let h = panel.hit(ray) else { continue }
            if best == nil || h.distance < best!.distance {
                best = PanelHit(panel: panel, button: panel.button(atU: h.u, v: h.v),
                                distance: h.distance, point: ray.point(at: h.distance))
            }
        }
        return best
    }
}
