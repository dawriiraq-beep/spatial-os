import Foundation
import Observation

/// Adaptive thermal & battery policy: watches `ProcessInfo.thermalState` and tells the rest of the app
/// how much work it may do (frame rates, web snapshot rates / resolution, particles).
@MainActor
@Observable
final class ThermalGovernor {
    static let shared = ThermalGovernor()

    enum Level: Int, Comparable {
        case nominal = 0, fair, serious, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    private(set) var level: Level = .nominal

    private init() {
        refresh()
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: level = .nominal
        case .fair: level = .fair
        case .serious: level = .serious
        case .critical: level = .critical
        @unknown default: level = .fair
        }
    }

    /// Display-link frame-rate ceiling.
    var maxFramesPerSecond: Int { [120, 90, 60, 30][level.rawValue] }
    /// Capture rate of the focused web window (its own 30 Hz clock, independent of the 120 Hz render loop).
    var focusedWebFPS: Double { [30, 30, 20, 12][level.rawValue] }
    /// Capture rate of windows nobody is looking at.
    var backgroundWebFPS: Double { [6, 4, 2, 1][level.rawValue] }
    /// Render-resolution multiplier (relative to the viewport) for inactive web windows.
    var inactiveResolutionScale: Double { [1.0, 0.75, 0.5, 0.35][level.rawValue] }
    var particlesEnabled: Bool { level < .serious }
    var title: String {
        switch level {
        case .nominal: return "Cool"
        case .fair: return "Warm"
        case .serious: return "Hot — reduced quality"
        case .critical: return "Very hot — minimal mode"
        }
    }
}
