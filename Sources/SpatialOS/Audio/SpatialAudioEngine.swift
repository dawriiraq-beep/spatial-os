@preconcurrency import AVFoundation
import Foundation
import simd

/// Attention-driven media audio. SpatialOS plays **no interface sounds**: every pinch, tap, gaze focus, dwell
/// click, window open / close and snap is felt as a soft haptic tick (`HapticsEngine`) and never heard — the
/// only audio is the media inside the windows.
///
/// Window media volume follows attention: the window you look at / touch is brought up while side windows are
/// ducked (smoothed so changes are never abrupt), further shaped by distance and viewing angle.
@MainActor
final class SpatialAudioEngine {
    private var smoothedGain: [UUID: Float] = [:]
    private(set) var isActive = false
    private var observingInterruptions = false

    /// Activates the playback audio session (media in windows plays even with the silent switch on).
    func start() {
        let session = AVAudioSession.sharedInstance()
        if !isActive {
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
            isActive = true
        }
        guard !observingInterruptions else { return }
        observingInterruptions = true
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                guard let self, let raw, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self.isActive = false
                self.start()
            }
        }
    }

    // MARK: Per-frame update

    func update(listener: simd_float4x4, windows: [SpatialWindow], dt: Float) {
        let pos = listener.translation
        let fwd = listener.forward
        if smoothedGain.count > windows.count {
            let live = Set(windows.map(\.id))
            smoothedGain = smoothedGain.filter { live.contains($0.key) }
        }

        let maxAttention = windows.map(\.attention).max() ?? 0
        let k = smoothingFactor(rate: 7, dt: dt)

        for window in windows {
            let toWindow = window.position - pos
            let distance = max(simd_length(toWindow), 0.2)
            let direction = toWindow / distance
            let alignment = max(simd_dot(direction, fwd), 0)

            // Attention shaping: with a focused window the others duck to ~14 %.
            let base: Float = maxAttention < 0.05 ? 0.55 : 0.14 + 0.86 * clamp(window.attention, 0, 1)
            let angleFactor = 0.78 + 0.22 * alignment
            let distanceFactor = clamp(1.25 / (0.6 + 0.4 * distance), 0.45, 1.0)
            // Minimized windows keep playing quietly (like a background tab).
            let minimized: Float = window.isMinimized ? 0.25 : 1
            let target = clamp(base * angleFactor * distanceFactor * minimized, 0, 1)

            let previous = smoothedGain[window.id] ?? target
            let next = previous + (target - previous) * k
            smoothedGain[window.id] = next
            window.content.setSpatialGain(next)
        }
    }
}
