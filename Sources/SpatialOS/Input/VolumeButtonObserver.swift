@preconcurrency import AVFoundation
import MediaPlayer
import UIKit

/// Volume up / down presses **without a camera session** (VR headset mode, where ARKit and the camera are off).
///
/// `AVCaptureEventInteraction` only receives the hardware buttons while an `AVCaptureSession` is actively
/// capturing; with the camera off, a press just changes the system volume. This observer watches
/// `AVAudioSession.outputVolume` instead: every change that is not our own reset is one press (+1 up, −1 down).
/// After each press the volume is put back to the user's own level (kept 0.1…0.9 so a press still registers at
/// either end) through a hidden `MPVolumeView` slider, which also keeps the system volume HUD out of the headset
/// view. The exact volume in effect before `start` is restored by `stop`.
/// Whenever a capture session *is* running, the capture interaction consumes the press first and the volume never
/// moves, so a press is never delivered twice.
@MainActor
final class VolumeButtonObserver {
    var onPress: (@MainActor (Int) -> Void)?

    private let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    private var observation: NSKeyValueObservation?
    private var savedVolume: Float?
    /// Value we last set ourselves; changes back to it are resets, not presses.
    private var expected: Float = 0.5
    /// Level presses are reset to: the user's volume at `start`, kept away from 0 and 1.
    private var restLevel: Float = 0.5

    var isRunning: Bool { observation != nil }

    /// Starts listening. `view` hosts the (practically invisible) volume view that suppresses the system HUD.
    func start(in view: UIView) {
        guard observation == nil else { return }
        volumeView.alpha = 0.011
        volumeView.isUserInteractionEnabled = false
        view.addSubview(volumeView)
        volumeView.layoutIfNeeded()
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        let current = session.outputVolume
        savedVolume = current
        restLevel = min(max(current, 0.1), 0.9)
        setSystemVolume(restLevel)
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor in self?.volumeChanged(to: value) }
        }
    }

    func stop() {
        guard let observation else { return }
        observation.invalidate()
        self.observation = nil
        if let saved = savedVolume { setSystemVolume(saved) }
        savedVolume = nil
        volumeView.removeFromSuperview()
    }

    private func volumeChanged(to value: Float) {
        guard observation != nil else { return }
        let delta = value - expected
        // Our own reset (or a no-op notification): ignore.
        guard abs(delta) > 0.001 else { return }
        onPress?(delta > 0 ? +1 : -1)
        setSystemVolume(restLevel)
    }

    private func setSystemVolume(_ value: Float) {
        expected = value
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = value
        slider.sendActions(for: .valueChanged)
    }
}
