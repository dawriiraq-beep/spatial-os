@preconcurrency import AVFoundation
import AVKit
import UIKit

/// iPhone 16 Pro Max Camera Control + volume buttons.
///
///  • Camera Control light-press swipe: the system shows two capture controls — a "Window Depth"
///    slider (pull the selected window toward you / push it away) and an "Immersion" picker
///    (0 / 25 / 50 / 75 / 100 %). Both are published through an input-less `AVCaptureSession`
///    so the camera stays free for ARKit.
///  • Full press (while the controls are active) → `onPin` (lock / unlock the window in place).
///  • Volume up / down (works inside a headset, no touch needed) → `onNudge(+1 / -1)`.
@MainActor
final class CameraControlBridge: NSObject, AVCaptureSessionControlsDelegate {
    var onDepth: (@MainActor (Float) -> Void)?
    var onImmersionIndex: (@MainActor (Int) -> Void)?
    var onPin: (@MainActor () -> Void)?
    /// +1 = push away, -1 = pull closer.
    var onNudge: (@MainActor (Int) -> Void)?

    private var session: AVCaptureSession?
    private var slider: AVCaptureSlider?
    private var picker: AVCaptureIndexPicker?
    private(set) var controlsActive = false
    private let sessionQueue = DispatchQueue(label: "com.spatialos.cameracontrol")

    /// Routes physical-button events (Camera Control press, volume up / down) to this app for `view`.
    @available(iOS 18.0, *)
    func install(on view: UIView) {
        let interaction = AVCaptureEventInteraction(
            primaryAction: { @Sendable [weak self] event in
                let ended = event.phase == .ended
                Task { @MainActor in
                    guard ended, let self else { return }
                    if self.controlsActive { self.onPin?() } else { self.onNudge?(+1) }
                }
            },
            secondaryAction: { @Sendable [weak self] event in
                let ended = event.phase == .ended
                Task { @MainActor in
                    guard ended, let self else { return }
                    self.onNudge?(-1)
                }
            })
        view.addInteraction(interaction)
    }

    /// Publishes the Camera Control sliders. Safe to call repeatedly; no-op on devices without them.
    func configureControls(depth: Float, immersionIndex: Int) {
        guard session == nil else {
            slider?.value = depth
            picker?.selectedIndex = immersionIndex
            return
        }
        let session = AVCaptureSession()
        guard session.supportsControls else { return }

        let slider = AVCaptureSlider("Window Depth", symbolName: "arrow.up.and.down.circle", in: 0.5...6.0, step: 0.05)
        slider.value = depth.clamped(to: 0.5...6.0)
        slider.setActionQueue(.main) { @Sendable [weak self] value in
            Task { @MainActor in self?.onDepth?(value) }
        }
        let picker = AVCaptureIndexPicker("Immersion", symbolName: "circle.lefthalf.filled",
                                          localizedIndexTitles: ["Off", "25%", "50%", "75%", "100%"])
        picker.selectedIndex = immersionIndex
        picker.setActionQueue(.main) { @Sendable [weak self] index in
            Task { @MainActor in self?.onImmersionIndex?(index) }
        }

        if session.canAddControl(slider) { session.addControl(slider) }
        if session.canAddControl(picker) { session.addControl(picker) }
        session.setControlsDelegate(self, queue: .main)
        self.session = session
        self.slider = slider
        self.picker = picker
        let box = UncheckedBox(session)
        sessionQueue.async { box.value.startRunning() }
    }

    func stopControls() {
        guard let session else { return }
        let box = UncheckedBox(session)
        sessionQueue.async { box.value.stopRunning() }
        self.session = nil
        slider = nil
        picker = nil
        controlsActive = false
    }

    // MARK: AVCaptureSessionControlsDelegate

    nonisolated func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        Task { @MainActor [weak self] in self?.controlsActive = true }
    }

    nonisolated func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}

    nonisolated func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}

    nonisolated func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        Task { @MainActor [weak self] in self?.controlsActive = false }
    }
}
