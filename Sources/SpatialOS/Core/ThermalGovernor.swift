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
    /// `takeSnapshot` rate of the one active (focused) web window — its own 15 Hz clock, independent of the
    /// 120 Hz render / touch loop.
    var focusedWebFPS: Double { [15, 15, 12, 8][level.rawValue] }
    /// `takeSnapshot` rate of every other (background) web window.
    var backgroundWebFPS: Double { [2, 2, 1, 1][level.rawValue] }
    /// Capture-size multiplier of the active window's texture (≤ 960 px wide).
    var activeResolutionScale: Double { [1.0, 1.0, 0.85, 0.7][level.rawValue] }
    /// Capture-size multiplier for background windows (0.75 of the ≤ 960 px texture).
    var inactiveResolutionScale: Double { [0.75, 0.75, 0.6, 0.45][level.rawValue] }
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
