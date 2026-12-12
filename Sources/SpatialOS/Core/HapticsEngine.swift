import CoreHaptics
import UIKit

/// Precise haptic feedback for gaze, pinch and window interactions (CoreHaptics),
/// falling back to UIKit generators on hardware without a Taptic engine.
@MainActor
final class HapticsEngine {
    enum Cue: String {
        case gazeFocus, pinchDown, pinchUp, snap, cinema, tap, error, windowOpen
    }

    private var engine: CHHapticEngine?
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var lastPlayed: [Cue: CFTimeInterval] = [:]
    private let fallbackLight = UIImpactFeedbackGenerator(style: .light)
    private let fallbackMedium = UIImpactFeedbackGenerator(style: .medium)

    init() {
        startEngine()
    }

    private func startEngine() {
        guard supportsHaptics else { return }
        do {
            let e = try CHHapticEngine()
            e.isAutoShutdownEnabled = true
            e.playsHapticsOnly = true
            e.stoppedHandler = { @Sendable _ in }
            e.resetHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.restart() }
            }
            try e.start()
            engine = e
        } catch {
            engine = nil
        }
    }

    private func restart() {
        engine = nil
        startEngine()
    }

    func play(_ cue: Cue) {
        let now = CACurrentMediaTime()
        let minGap: CFTimeInterval = cue == .gazeFocus ? 0.07 : 0.02
        if let last = lastPlayed[cue], now - last < minGap { return }
        lastPlayed[cue] = now

        guard let engine else {
            playFallback(cue)
            return
        }
        do {
            let pattern = try CHHapticPattern(events: events(for: cue), parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try engine.start()
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            playFallback(cue)
        }
    }

    private func playFallback(_ cue: Cue) {
        switch cue {
        case .gazeFocus, .pinchUp, .tap: fallbackLight.impactOccurred()
        default: fallbackMedium.impactOccurred()
        }
    }

    private func transient(_ t: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient,
                      parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                                   CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)],
                      relativeTime: t)
    }

    private func continuous(_ t: TimeInterval, _ duration: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous,
                      parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                                   CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)],
                      relativeTime: t, duration: duration)
    }

    private func events(for cue: Cue) -> [CHHapticEvent] {
        switch cue {
        case .gazeFocus:
            return [transient(0, 0.30, 0.85)]
        case .pinchDown:
            return [transient(0, 0.80, 0.60)]
        case .pinchUp:
            return [transient(0, 0.50, 0.30)]
        case .tap:
            return [transient(0, 0.65, 0.70), transient(0.045, 0.30, 0.40)]
        case .snap:
            return [transient(0, 0.90, 0.90), transient(0.06, 0.45, 0.50), continuous(0.0, 0.10, 0.20, 0.2)]
        case .cinema:
            return [continuous(0, 0.28, 0.45, 0.25), transient(0.28, 0.9, 0.7)]
        case .windowOpen:
            return [transient(0, 0.55, 0.45), transient(0.07, 0.75, 0.65)]
        case .error:
            return [transient(0, 0.9, 0.9), transient(0.09, 0.9, 0.9), transient(0.18, 0.9, 0.9)]
        }
    }
}
