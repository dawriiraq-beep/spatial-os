import CoreHaptics
import UIKit

/// Silent, soft haptic feedback for gaze, pinch and window interactions (no sound is ever played).
///
///  • Clicks (air pinch, tap, dwell click, volume-button click) are one light physical tick:
///    `UIImpactFeedbackGenerator(style: .light)` at intensity 0.65, kept `prepare()`d so the Taptic Engine is
///    spun up before the click and fires with no latency.
///  • Gaze focus is the same generator at a whisper (0.3).
///  • Snap / cinema / window-open / error are short, soft CoreHaptics patterns (UIKit fallback without them).
@MainActor
final class HapticsEngine {
    enum Cue: String {
        case gazeFocus, pinchDown, snap, cinema, tap, error, windowOpen
    }

    /// Intensity of the single soft click (pinch / tap / dwell / volume button).
    static let clickIntensity: CGFloat = 0.65
    static let focusIntensity: CGFloat = 0.3

    private var engine: CHHapticEngine?
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var lastPlayed: [Cue: CFTimeInterval] = [:]
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private var lastPrepare: CFTimeInterval = 0

    init() {
        lightImpact.prepare()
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

    /// Spins the Taptic Engine up for an imminent click (a hand entered the camera, a pointer is hovering).
    /// A prepared generator stays ready for a few seconds; calls are throttled.
    func prepareClick() {
        let now = CACurrentMediaTime()
        guard now - lastPrepare > 0.5 else { return }
        lastPrepare = now
        lightImpact.prepare()
    }

    /// The one silent click: light impact at 0.65, re-prepared for the next one.
    func softClick() {
        let now = CACurrentMediaTime()
        if let last = lastPlayed[.tap], now - last < 0.04 { return }
        lastPlayed[.tap] = now
        lightImpact.impactOccurred(intensity: Self.clickIntensity)
        lightImpact.prepare()
        lastPrepare = now
    }

    func play(_ cue: Cue) {
        switch cue {
        case .pinchDown, .tap:
            softClick()
            return
        case .gazeFocus:
            let now = CACurrentMediaTime()
            if let last = lastPlayed[.gazeFocus], now - last < 0.07 { return }
            lastPlayed[.gazeFocus] = now
            lightImpact.impactOccurred(intensity: Self.focusIntensity)
            lightImpact.prepare()
            return
        case .snap, .cinema, .error, .windowOpen:
            break
        }
        let now = CACurrentMediaTime()
        if let last = lastPlayed[cue], now - last < 0.02 { return }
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
        case .error: softImpact.impactOccurred(intensity: 0.9)
        default: softImpact.impactOccurred(intensity: 0.55)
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

    /// Soft patterns only (low sharpness): felt, never buzzy.
    private func events(for cue: Cue) -> [CHHapticEvent] {
        switch cue {
        case .snap:
            return [transient(0, 0.55, 0.35), continuous(0.0, 0.06, 0.15, 0.1)]
        case .cinema:
            return [continuous(0, 0.24, 0.30, 0.15), transient(0.24, 0.6, 0.35)]
        case .windowOpen:
            return [transient(0, 0.40, 0.30), transient(0.07, 0.55, 0.35)]
        case .error:
            return [transient(0, 0.7, 0.5), transient(0.1, 0.7, 0.5)]
        case .gazeFocus, .pinchDown, .tap:
            return [transient(0, Float(Self.clickIntensity), 0.4)]
        }
    }
}
