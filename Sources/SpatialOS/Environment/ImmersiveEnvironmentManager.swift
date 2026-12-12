import Observation
import QuartzCore
import simd

enum ImmersiveEnvironment: Int, CaseIterable, Identifiable, Sendable {
    case imax = 0
    case mountain = 1
    case nebula = 2
    case garden = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .imax: return "IMAX Cinema"
        case .mountain: return "Night Summit"
        case .nebula: return "Cosmic Nebula"
        case .garden: return "Zen Garden"
        }
    }

    var arabicTitle: String {
        switch self {
        case .imax: return "قاعة IMAX"
        case .mountain: return "قمة جبلية"
        case .nebula: return "السديم الكوني"
        case .garden: return "الحديقة اليابانية"
        }
    }

    var symbol: String {
        switch self {
        case .imax: return "film.fill"
        case .mountain: return "mountain.2.fill"
        case .nebula: return "sparkles"
        case .garden: return "cloud.rain.fill"
        }
    }
}

/// Owns the 360° world, the Immersion Dial value (0 % = your real room through the camera,
/// 100 % = fully virtual) and the per-frame state the scene renderer needs.
@MainActor
@Observable
final class ImmersiveEnvironmentManager {
    private(set) var current: ImmersiveEnvironment?
    /// Dial target 0…1 (what the user asked for).
    private(set) var immersionTarget: Float = 0

    @ObservationIgnored private(set) var immersion: Float = 0          // smoothed, drives rendering
    @ObservationIgnored private var ambient = SIMD3<Float>(0.15, 0.15, 0.18)
    @ObservationIgnored private var rippleCenter = SIMD2<Float>.zero
    @ObservationIgnored private var rippleWorld = SIMD3<Float>.zero
    @ObservationIgnored private var rippleStart: CFTimeInterval = -100
    @ObservationIgnored private var lastRippleTime: CFTimeInterval = 0

    var isImmersed: Bool { current != nil && immersion > 0.02 }
    var percentText: String { "\(Int((immersionTarget * 100).rounded()))%" }

    @ObservationIgnored private var pending: ImmersiveEnvironment?
    @ObservationIgnored private var resumeTarget: Float = 0.85

    /// Switches world. When another world is already showing, it fades out, then the new one fades in.
    func select(_ environment: ImmersiveEnvironment?) {
        guard let environment else {
            pending = nil
            current = nil
            immersionTarget = 0
            return
        }
        if let c = current, c != environment, immersion > 0.08 {
            resumeTarget = immersionTarget > 0.05 ? immersionTarget : 0.85
            pending = environment
            immersionTarget = 0
        } else {
            current = environment
            if immersionTarget < 0.05 { immersionTarget = 0.85 }
        }
    }

    /// Per-world light colour influence on window glass (blended in by the immersion level).
    var lightingInfluence: (ambient: Float, warmth: Float, weight: Float) {
        let weight = clamp(immersion * 1.3, 0, 1)
        switch current {
        case .imax: return (clamp(0.25 + (ambient.x + ambient.y + ambient.z) * 0.6, 0.2, 1.4), 0.1, weight)
        case .mountain: return (0.35, -0.85, weight)
        case .nebula: return (0.55, -0.35, weight)
        case .garden: return (0.55, 0.05, weight)
        case nil: return (1, 0, 0)
        }
    }

    /// The user asked for a fully virtual world (dial at 100 %, or a world switch that will land at 100 %).
    /// Only this — never the smoothed fade value — may switch the camera off.
    var wantsFullImmersion: Bool {
        if pending != nil { return resumeTarget >= 0.999 }
        return current != nil && immersionTarget >= 0.999
    }

    /// Back to the live camera at once: no world, 0 % target and 0 % rendered (no fade left on screen).
    func resetToPassthrough() {
        pending = nil
        current = nil
        immersionTarget = 0
        immersion = 0
    }

    func setImmersion(_ value: Float) {
        var v = value.clamped(to: 0...1)
        // Detents at both ends so 0 % (live camera) and 100 % (full world) are always reachable exactly.
        if v > 0.985 { v = 1 } else if v < 0.01 { v = 0 }
        immersionTarget = v
        if current == nil && immersionTarget > 0 { current = .imax }
    }

    func nudgeImmersion(by delta: Float) {
        setImmersion(immersionTarget + delta)
    }

    /// Cycles to the next world (wraps to "off").
    func cycle() {
        guard let c = current else { select(.imax); return }
        let next = ImmersiveEnvironment(rawValue: c.rawValue + 1)
        select(next)
    }

    func update(dt: Float, now: CFTimeInterval, viewer: SIMD3<Float>, windows: [SpatialWindow],
                focusedID: UUID?, pointerRay: Ray) -> EnvironmentState {
        immersion += (immersionTarget - immersion) * smoothingFactor(rate: 3.2, dt: dt)
        if let next = pending, immersion < 0.04 {
            current = next
            pending = nil
            immersionTarget = resumeTarget
        }

        // Light spill: follow the average colour of the window being watched.
        let source = windows.first { $0.id == focusedID } ?? windows.last
        let target = (source?.content.texture.averageColor ?? SIMD3<Float>(0.1, 0.1, 0.12)) * 1.7
        ambient += (target - ambient) * smoothingFactor(rate: 3, dt: dt)

        let floorY = viewer.y - 1.45

        // Interactive ripples where the user looks at the garden floor.
        if current == .garden, pointerRay.direction.y < -0.05 {
            let t = (floorY - pointerRay.origin.y) / pointerRay.direction.y
            if t > 0, t < 9 {
                let p = pointerRay.point(at: t)
                if now - lastRippleTime > 0.7 || simd_distance(p, rippleWorld) > 0.8 {
                    rippleWorld = p
                    rippleCenter = SIMD2<Float>(p.x - viewer.x, p.z - viewer.z)
                    rippleStart = now
                    lastRippleTime = now
                }
            }
        }
        return EnvironmentState(
            id: current?.rawValue,
            immersion: immersion,
            ambient: ambient,
            viewer: viewer,
            floorY: floorY,
            rippleCenter: SIMD2<Float>(rippleWorld.x - viewer.x, rippleWorld.z - viewer.z),
            rippleAge: Float(now - rippleStart))
    }
}
