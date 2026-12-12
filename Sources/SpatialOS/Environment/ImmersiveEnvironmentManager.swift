import Observation
import QuartzCore
import simd

/// The 360° environments. Together with "your room" (the live camera at 0 % immersion, not a case here) they
/// are the launcher's seven environments. Raw values are the shader ids in `Environments.metal`
/// (`environmentSurface`) and the particle / light presets in `EnvironmentVisual`, and they are persisted in
/// saved workspaces: never renumber — retired ids (2, 4, 5) simply restore as your room.
/// Case order is the order shown in the launcher (right to left).
enum ImmersiveEnvironment: Int, CaseIterable, Identifiable, Sendable {
    /// Pure black void, ARKit / camera off (coolest, longest battery): a private cinema for the windows.
    case darkCinema = 6
    case beach = 3
    case seaSunrise = 7
    case lake = 0
    case starryNight = 1
    case luxuryLounge = 8

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .darkCinema: return "Dark Cinema"
        case .beach: return "Beach"
        case .seaSunrise: return "Sea Sunrise"
        case .lake: return "Lake"
        case .starryNight: return "Starry Night"
        case .luxuryLounge: return "Luxury Lounge"
        }
    }

    var arabicTitle: String {
        switch self {
        case .darkCinema: return "سينما مظلمة"
        case .beach: return "شاطئ"
        case .seaSunrise: return "شروق البحر"
        case .lake: return "بحيرة"
        case .starryNight: return "ليل النجوم"
        case .luxuryLounge: return "صالة فخمة"
        }
    }

    var symbol: String {
        switch self {
        case .darkCinema: return "film.fill"
        case .beach: return "beach.umbrella.fill"
        case .seaSunrise: return "sunrise.fill"
        case .lake: return "mountain.2.fill"
        case .starryNight: return "moon.stars.fill"
        case .luxuryLounge: return "sofa.fill"
        }
    }

    /// Two sRGB gradient stops (top, bottom) for the environment's launcher icon.
    var previewColors: (top: SIMD3<Double>, bottom: SIMD3<Double>) {
        switch self {
        case .darkCinema: return (SIMD3(0.20, 0.20, 0.23), SIMD3(0.01, 0.01, 0.02))
        case .beach: return (SIMD3(0.40, 0.80, 1.00), SIMD3(0.95, 0.84, 0.58))
        case .seaSunrise: return (SIMD3(1.00, 0.62, 0.35), SIMD3(0.18, 0.24, 0.50))
        case .lake: return (SIMD3(0.98, 0.62, 0.48), SIMD3(0.20, 0.30, 0.55))
        case .starryNight: return (SIMD3(0.10, 0.12, 0.32), SIMD3(0.45, 0.28, 0.18))
        case .luxuryLounge: return (SIMD3(0.80, 0.58, 0.30), SIMD3(0.20, 0.10, 0.07))
        }
    }

    /// Pure black at full immersion: opens straight at 100 % so the camera turns off at once.
    var isDarkCinema: Bool { self == .darkCinema }

    /// Immersion the environment opens at from the launcher (the dial adjusts it afterwards).
    var defaultImmersion: Float { isDarkCinema ? 1 : 0.85 }

    /// Environments whose floor is open water: gaze ripples spread where you look down.
    var hasWaterFloor: Bool { self == .lake || self == .seaSunrise }

    /// Window-glass tint while immersed: (ambient 0…2, warmth −1 cool … +1 warm).
    var glassLight: (ambient: Float, warmth: Float) {
        switch self {
        case .darkCinema: return (0.30, 0.0)
        case .beach: return (1.20, 0.15)
        case .seaSunrise: return (0.85, 0.70)
        case .lake: return (0.70, 0.55)
        case .starryNight: return (0.32, -0.55)
        case .luxuryLounge: return (0.60, 0.60)
        }
    }

    /// Key light (linear colour, lux, direction as elevation / azimuth from the environment's front).
    var keyLight: (color: SIMD3<Float>, lux: Float, elevation: Float, azimuth: Float) {
        switch self {
        case .darkCinema: return (SIMD3(1, 1, 1), 0, 0.5, 0.0)
        case .beach: return (SIMD3(1.00, 0.96, 0.88), 2600, 0.75, 0.5)
        case .seaSunrise: return (SIMD3(1.00, 0.62, 0.38), 1500, 0.05, 0.0)
        case .lake: return (SIMD3(1.00, 0.66, 0.50), 1600, 0.07, 0.0)
        case .starryNight: return (SIMD3(0.55, 0.65, 1.00), 380, 0.75, 2.2)
        case .luxuryLounge: return (SIMD3(1.00, 0.72, 0.42), 700, 0.6, 3.1)
        }
    }
}

/// Owns the 360° environment, the Immersion Dial value (0 % = your real room through the camera,
/// 100 % = fully virtual) and the per-frame state the scene renderer needs.
///
/// Progressive immersion: the environment opens as a soft-edged portal in front of you (anchored to the heading
/// you had when it appeared) that widens with the dial until it wraps around at 100 %.
@MainActor
@Observable
final class ImmersiveEnvironmentManager {
    private(set) var current: ImmersiveEnvironment?
    /// Dial target 0…1 (what the user asked for).
    private(set) var immersionTarget: Float = 0

    @ObservationIgnored private(set) var immersion: Float = 0          // smoothed, drives rendering
    @ObservationIgnored private var rippleWorld = SIMD3<Float>.zero
    @ObservationIgnored private var rippleStart: CFTimeInterval = -100
    @ObservationIgnored private var lastRippleTime: CFTimeInterval = 0
    /// Heading: the sphere's front (−Z) faces where the viewer looked when the environment appeared.
    @ObservationIgnored private var heading = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    @ObservationIgnored private var headingWorld: ImmersiveEnvironment?

    var isImmersed: Bool { current != nil && immersion > 0.02 }
    var percentText: String { "\(Int((immersionTarget * 100).rounded()))%" }

    @ObservationIgnored private var pending: ImmersiveEnvironment?
    @ObservationIgnored private var resumeTarget: Float = 0.85

    /// Switches environment. When another one is already showing, it fades out, then the new one fades in.
    func select(_ environment: ImmersiveEnvironment?) {
        guard let environment else {
            pending = nil
            current = nil
            immersionTarget = 0
            return
        }
        if let c = current, c != environment, immersion > 0.08 {
            resumeTarget = environment.isDarkCinema ? 1 : (immersionTarget > 0.05 ? immersionTarget : environment.defaultImmersion)
            pending = environment
            immersionTarget = 0
        } else {
            pending = nil
            current = environment
            if environment.isDarkCinema || immersionTarget < 0.05 { immersionTarget = environment.defaultImmersion }
        }
    }

    /// Selects `environment` at an exact immersion (workspace restore).
    func select(_ environment: ImmersiveEnvironment?, immersion value: Float) {
        select(environment)
        guard environment != nil else { return }
        if pending != nil { resumeTarget = value.clamped(to: 0.05...1) } else { setImmersion(value) }
    }

    /// Per-environment light colour influence on window glass (blended in by the immersion level).
    var lightingInfluence: (ambient: Float, warmth: Float, weight: Float) {
        let weight = clamp(immersion * 1.3, 0, 1)
        guard let world = current else { return (1, 0, 0) }
        let glass = world.glassLight
        return (glass.ambient, glass.warmth, weight)
    }

    /// The user asked for a fully virtual environment (dial at 100 %, or a switch that will land at 100 %).
    /// Only this — never the smoothed fade value — may switch the camera off.
    var wantsFullImmersion: Bool {
        if pending != nil { return resumeTarget >= 0.999 }
        return current != nil && immersionTarget >= 0.999
    }

    /// Back to the live camera at once: no environment, 0 % target and 0 % rendered (no fade left on screen).
    func resetToPassthrough() {
        pending = nil
        current = nil
        immersionTarget = 0
        immersion = 0
    }

    func setImmersion(_ value: Float) {
        var v = value.clamped(to: 0...1)
        // Detents at both ends so 0 % (live camera) and 100 % (full environment) are always reachable exactly.
        if v > 0.985 { v = 1 } else if v < 0.01 { v = 0 }
        immersionTarget = v
        if current == nil && immersionTarget > 0 { current = .lake }
    }

    func nudgeImmersion(by delta: Float) {
        setImmersion(immersionTarget + delta)
    }

    /// Cycles to the next environment in launcher order (wraps to your room).
    func cycle() {
        let all = ImmersiveEnvironment.allCases
        guard let c = current, let index = all.firstIndex(of: c) else {
            select(all.first)
            return
        }
        let next = all.index(after: index)
        select(next < all.endIndex ? all[next] : nil)
    }

    func update(dt: Float, now: CFTimeInterval, viewer: SIMD3<Float>, viewerForward: SIMD3<Float>,
                pointerRay: Ray) -> EnvironmentState {
        immersion += (immersionTarget - immersion) * smoothingFactor(rate: 3.2, dt: dt)
        if immersion < 0.0005 && immersionTarget == 0 { immersion = 0 }
        if let next = pending, immersion < 0.04 {
            current = next
            pending = nil
            immersionTarget = resumeTarget
        }
        // A newly shown environment opens in front of the viewer.
        if current != headingWorld {
            headingWorld = current
            let f = SIMD3<Float>(viewerForward.x, 0, viewerForward.z)
            heading = simd_length(f) > 1e-3 ? yawFacing(-simd_normalize(f)) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        }

        let floorY = viewer.y - 1.45

        // Interactive ripples where the user looks at the water.
        if let world = current, world.hasWaterFloor, pointerRay.direction.y < -0.05 {
            let t = (floorY - pointerRay.origin.y) / pointerRay.direction.y
            if t > 0, t < 9 {
                let p = pointerRay.point(at: t)
                if now - lastRippleTime > 0.7 || simd_distance(p, rippleWorld) > 0.8 {
                    rippleWorld = p
                    rippleStart = now
                    lastRippleTime = now
                }
            }
        }

        // Key light (world space): direction from the environment's front, colour / strength per environment.
        var lightColor = SIMD3<Float>(1, 1, 1)
        var lightLux: Float = 0
        var lightDirection = SIMD3<Float>(0, -1, 0)
        if let world = current {
            let key = world.keyLight
            lightColor = key.color
            lightLux = key.lux
            if world == .luxuryLounge {
                // Warm lamps breathing very slowly.
                lightLux *= Float(0.92 + 0.08 * sin(now * 0.4))
            }
            // Light travels from the source toward the viewer.
            let toSource = heading.act(SIMD3<Float>(sinf(key.azimuth) * cosf(key.elevation), sinf(key.elevation),
                                                    -cosf(key.azimuth) * cosf(key.elevation)))
            lightDirection = -toSource
        }

        return EnvironmentState(
            id: current?.rawValue,
            immersion: immersion,
            heading: heading,
            viewer: viewer,
            floorY: floorY,
            rippleCenter: SIMD2<Float>(rippleWorld.x - viewer.x, rippleWorld.z - viewer.z),
            rippleAge: Float(now - rippleStart),
            waterFloor: current?.hasWaterFloor ?? false,
            particlesAllowed: !(current?.isDarkCinema ?? false),
            lightColor: lightColor,
            lightLux: lightLux,
            lightDirection: lightDirection)
    }
}
