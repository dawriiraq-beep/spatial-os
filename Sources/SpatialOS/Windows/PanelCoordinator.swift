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

/// World pose of the 3D keyboard panel.
struct KeyboardPlacement {
    var position: SIMD3<Float>
    var orientation: simd_quatf

    /// Lean the panel back by `GlassKeyboardLayout.tiltDegrees` (rotation about local −X): its normal tips up
    /// toward the user's eyes, its top edge leans away. No roll, ever.
    static let tilt = simd_quatf(angle: -GlassKeyboardLayout.tiltDegrees * .pi / 180, axis: SIMD3<Float>(1, 0, 0))

    /// Docked directly under `window`: the keyboard's top edge sits 0.12 m below the window's glass control
    /// capsule (the white grab pill floats in that gap and stays grabbable), 7 cm toward the user so it never
    /// intersects the window chrome, aligned with the window's heading and tilted 15° toward the user.
    @MainActor
    static func below(_ window: SpatialWindow) -> KeyboardPlacement {
        let s = window.scale
        let chromeBottom = (window.geometry.height / 2 + ControlBarLayout.gap + ControlBarLayout.height) * s
        // The gap grows with enlarged windows so the panel never covers the (scaled) grab-pill hit box.
        let top = SIMD3<Float>(0, -chromeBottom - 0.12 * max(s, 1), 0.07)
        let half = GlassKeyboardLayout.panelSize.y / 2
        let angle = GlassKeyboardLayout.tiltDegrees * .pi / 180
        // In window space the tilted panel's top edge is half · (0, cos θ, −sin θ) away from its centre.
        let center = top + SIMD3<Float>(0, -half * cosf(angle), half * sinf(angle))
        let heading = yawFacing(window.orientation.act(SIMD3<Float>(0, 0, 1)))
        return KeyboardPlacement(position: window.position + heading.act(center), orientation: heading * tilt)
    }

    /// Free-floating (no window to attach to, e.g. the assistant question): low in front of the viewer.
    static func free(viewer: ViewerPose) -> KeyboardPlacement {
        let p = viewer.position + viewer.horizontalForward * 0.9 + SIMD3<Float>(0, -0.42, 0)
        return KeyboardPlacement(position: p, orientation: yawFacing(viewer.position - p) * tilt)
    }
}

/// Content the coordinator needs each frame to draw / place the floating panels.
struct PanelContentState {
    var controlCenter: ControlCenterState
    var calibration: CalibrationState
    var answer: AnswerCardState?
    var controlCenterEnabled: Bool
    var keyboard: KeyboardArtworkState?
    /// Window the keyboard is docked under (nil → free-floating).
    var keyboardPlacement: KeyboardPlacement?
    /// Palm-flip quick capsule (time, battery, immersion, VR mode).
    var quick: QuickCapsuleState
}

/// Look-down mini dock + control center (VR / glasses), IPD calibration bar, assistant answer card,
/// the 3D keyboard and the visionOS Home View (curved icon grid).
@MainActor
final class PanelCoordinator {
    let controlCenter = SpatialPanel(id: "control-center", size: SIMD2<Float>(0.70, 0.45))
    let calibration = SpatialPanel(id: "calibration", size: SIMD2<Float>(0.9, 0.28))
    let answer = SpatialPanel(id: "answer", size: SIMD2<Float>(0.8, 0.5))

    let keyboard = SpatialPanel(id: "keyboard", size: GlassKeyboardLayout.panelSize)
    let dock = SpatialPanel(id: "dock", size: DockLayout.panelSize)
    /// visionOS palm-flip capsule: time, battery, immersion ±, VR mode, launcher.
    let quick = SpatialPanel(id: "quick", size: QuickCapsuleLayout.panelSize)
    /// Launcher: glass plate with three tabs + 10 floating icon sprites.
    let home = HomeView()

    var all: [SpatialPanel] { [controlCenter, calibration, answer, keyboard, dock, quick] + home.panels }

    /// Set by the app: panels the user asked for explicitly (not look-down / timers).
    var wantsKeyboard = false
    var controlCenterPinned = false

    /// Head pitch (sin) that reveals the mini dock: 25° down, hides again above 20°.
    static let dockShowPitch: Float = -0.423
    static let dockHidePitch: Float = -0.342
    /// Tilting further (40°) also opens the control center under the dock; hides above 34°.
    static let controlCenterShowPitch: Float = -0.643
    static let controlCenterHidePitch: Float = -0.559

    init() {
        keyboard.minRenderInterval = 0.06
        keyboard.cornerRadius = 0.09
        dock.minRenderInterval = 0.12
        dock.cornerRadius = 0.5
        quick.minRenderInterval = 0.1
        quick.cornerRadius = 0.5
    }

    /// The quick capsule stays up until this time (extended by every press on it).
    private(set) var quickUntil: CFTimeInterval = 0
    /// Quick capsule button under the pointer (set by the app each frame).
    var quickHighlight: String?
    static let quickDuration: CFTimeInterval = 8

    func toggleQuick(now: CFTimeInterval) {
        quickUntil = now < quickUntil ? 0 : now + Self.quickDuration
    }

    func keepQuickOpen(now: CFTimeInterval) {
        if now < quickUntil { quickUntil = now + Self.quickDuration }
    }

    func hideQuick() { quickUntil = 0 }

    /// Calibration bar stays visible until this time (or until "Done").
    var calibrationUntil: CFTimeInterval = 0
    var answerUntil: CFTimeInterval = 0

    private var lastKey: [String: String] = [:]
    private var lastRender: [String: CFTimeInterval] = [:]
    private var wasVisible: [String: Bool] = [:]
    private var keyboardVelocity = SIMD3<Float>.zero
    private var freeKeyboard: KeyboardPlacement?

    func showCalibration(until: CFTimeInterval) { calibrationUntil = until }
    func hideCalibration() { calibrationUntil = 0 }
    func showAnswer(until: CFTimeInterval) { answerUntil = until }
    func hideAnswer() { answerUntil = 0 }

    func update(dt: Float, now: CFTimeInterval, viewer: ViewerPose, state: PanelContentState) {
        let fade = smoothingFactor(rate: 9, dt: dt)
        let forward = simd_normalize(viewer.forward)

        // Mini dock: head tilted down 25° (hysteresis 20°).
        let dockPitch = dock.opacity > 0.05 ? Self.dockHidePitch : Self.dockShowPitch
        let looksDown = state.controlCenterEnabled && forward.y < dockPitch
        place(dock, visible: looksDown, fade: fade, viewer: viewer) {
            viewer.position + forward * 0.85
        }
        // Control center: deeper tilt (40°) opens it right under the dock; or pinned (palm / dock button).
        let ccPitch = controlCenter.opacity > 0.05 ? Self.controlCenterHidePitch : Self.controlCenterShowPitch
        let looksFarDown = state.controlCenterEnabled && forward.y < ccPitch
        place(controlCenter, visible: looksFarDown || controlCenterPinned, fade: fade, viewer: viewer) {
            if looksFarDown, dock.opacity > 0.05 {
                return dock.position + SIMD3<Float>(0, -(dock.size.y / 2 + 0.035 + controlCenter.size.y / 2), 0.02)
            }
            if controlCenterPinned && !looksFarDown {
                return viewer.position + viewer.horizontalForward * 0.85 + SIMD3<Float>(0, -0.08, 0)
            }
            return viewer.position + forward * 0.9
        }
        placeKeyboard(visible: wantsKeyboard && state.keyboard != nil, placement: state.keyboardPlacement,
                      fade: fade, dt: dt, viewer: viewer)
        home.update(dt: dt, now: now)
        // Quick capsule: on the eye line, a little closer than the windows (re-latched each time it opens).
        place(quick, visible: now < quickUntil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 0.75 + SIMD3<Float>(0, -0.10, 0)
        }
        if quick.opacity > 0.02 || now < quickUntil {
            let highlight = quick.hoverGlow > 0.3 ? quickHighlight : nil
            refresh(quick, key: "\(state.quick)|\(highlight ?? "")", now: now) {
                PanelRenderer.texture(QuickCapsuleArtwork(state: state.quick, highlight: highlight)).map {
                    ($0, QuickCapsuleLayout.buttons())
                }
            }
        }
        place(calibration, visible: now < calibrationUntil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.05 + SIMD3<Float>(0, -0.10, 0)
        }
        place(answer, visible: state.answer != nil && now < answerUntil, fade: fade, viewer: viewer) {
            viewer.position + viewer.horizontalForward * 1.15 + SIMD3<Float>(0, -0.08, 0)
        }

        // Artwork (re-rendered only when its content changes, at most 5×/s).
        if controlCenter.opacity > 0.02 || looksFarDown || controlCenterPinned {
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
            let highlight = dock.hoverGlow > 0.3 ? dockHighlight : nil
            refresh(dock, key: "dock|\(highlight ?? "")", now: now) {
                PanelRenderer.texture(DockArtwork(highlight: highlight)).map { ($0, DockLayout.buttons()) }
            }
        }
        placeArtworkExtras(now: now, state: state)
        if let a = state.answer, answer.opacity > 0.02 || now < answerUntil {
            refresh(answer, key: "\(a)", now: now) {
                PanelRenderer.texture(AnswerCardArtwork(state: a)).map { ($0, AnswerCardLayout.buttons()) }
            }
        }
    }

    /// Dock button under the gaze (set by the app each frame) — drawn with a soft glow.
    var dockHighlight: String?

    private func placeArtworkExtras(now: CFTimeInterval, state: PanelContentState) {
        if let k = state.keyboard, keyboard.opacity > 0.02 || wantsKeyboard {
            refresh(keyboard, key: "\(k)", now: now) {
                PanelRenderer.texture(GlassKeyboardArtwork(state: k)).map {
                    ($0, GlassKeyboardLayout.buttons(kind: k.kind, shift: k.shift, returnLabel: k.returnLabel))
                }
            }
        }
    }

    /// The keyboard follows its window every frame on a critically damped spring (no latching), keeps the
    /// window's heading and the fixed 15° tilt, and fades in / out.
    private func placeKeyboard(visible: Bool, placement: KeyboardPlacement?, fade: Float, dt: Float, viewer: ViewerPose) {
        let was = wasVisible[keyboard.id] ?? false
        wasVisible[keyboard.id] = visible
        if visible {
            let target: KeyboardPlacement
            if let placement {
                freeKeyboard = nil
                target = placement
            } else {
                if freeKeyboard == nil || !was { freeKeyboard = KeyboardPlacement.free(viewer: viewer) }
                target = freeKeyboard ?? KeyboardPlacement.free(viewer: viewer)
            }
            if !was || keyboard.opacity < 0.02 {
                keyboard.position = target.position
                keyboard.orientation = target.orientation
                keyboardVelocity = .zero
            } else {
                keyboard.position = springStep(keyboard.position, target.position, velocity: &keyboardVelocity,
                                               frequency: 4.5, dampingRatio: 1.0, dt: dt)
                keyboard.orientation = simd_slerp(keyboard.orientation, target.orientation, smoothingFactor(rate: 14, dt: dt))
            }
        } else {
            freeKeyboard = nil
        }
        keyboard.opacity += ((visible ? 1 : 0) - keyboard.opacity) * fade
        if !visible && keyboard.opacity < 0.01 { keyboard.opacity = 0 }
    }

    private func place(_ panel: SpatialPanel, visible: Bool, fade: Float, viewer: ViewerPose,
                       anchor: () -> SIMD3<Float>) {
        let was = wasVisible[panel.id] ?? false
        if visible && !was {
            panel.position = anchor()          // latch where it appeared so it stays put in the room
        }
        wasVisible[panel.id] = visible
        // Upright like a visionOS window: heading toward the viewer only (roll = 0 and no pitch), so the IPD /
        // lens calibration card, control center and answer card never lean with a tilted head.
        panel.orientation = yawFacing(viewer.position - panel.position)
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
