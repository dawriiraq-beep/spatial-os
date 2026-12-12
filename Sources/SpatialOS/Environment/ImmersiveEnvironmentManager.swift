import Observation
import QuartzCore
import simd

/// The six 360° worlds. Raw values are the shader ids in `Environments.metal` (`environmentSurface`) and the
/// particle / light presets in `EnvironmentVisual` — keep all three in sync.
enum ImmersiveEnvironment: Int, CaseIterable, Identifiable, Sendable {
    case alpineDawn = 0
    case desertNight = 1
    case aboveClouds = 2
    case tropicalLagoon = 3
    case imax = 4
    case rainyNeon = 5

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .alpineDawn: return "Alpine Lake Dawn"
        case .desertNight: return "Desert Night Stars"
        case .aboveClouds: return "Above the Clouds"
        case .tropicalLagoon: return "Tropical Lagoon"
        case .imax: return "IMAX Theater"
        case .rainyNeon: return "Rainy Neon Loft"
        }
    }

    var arabicTitle: String {
        switch self {
        case .alpineDawn: return "بحيرة جبلية عند الفجر"
        case .desertNight: return "صحراء ليلية تحت درب التبانة"
        case .aboveClouds: return "فوق السحاب الذهبي"
        case .tropicalLagoon: return "بحيرة استوائية"
        case .imax: return "قاعة سينما IMAX"
        case .rainyNeon: return "شرفة مطرية ليلية"
        }
    }

    var symbol: String {
        switch self {
        case .alpineDawn: return "mountain.2.fill"
        case .desertNight: return "moon.stars.fill"
        case .aboveClouds: return "cloud.sun.fill"
        case .tropicalLagoon: return "water.waves"
        case .imax: return "film.fill"
        case .rainyNeon: return "cloud.rain.fill"
        }
    }

    /// Two sRGB gradient stops (top, bottom) for the world's Home View icon.
    var previewColors: (top: SIMD3<Double>, bottom: SIMD3<Double>) {
        switch self {
        case .alpineDawn: return (SIMD3(0.98, 0.62, 0.48), SIMD3(0.20, 0.30, 0.55))
        case .desertNight: return (SIMD3(0.10, 0.12, 0.32), SIMD3(0.45, 0.28, 0.18))
        case .aboveClouds: return (SIMD3(1.00, 0.78, 0.42), SIMD3(0.55, 0.50, 0.75))
        case .tropicalLagoon: return (SIMD3(0.35, 0.75, 1.00), SIMD3(0.10, 0.80, 0.75))
        case .imax: return (SIMD3(0.30, 0.30, 0.38), SIMD3(0.04, 0.04, 0.06))
        case .rainyNeon: return (SIMD3(0.95, 0.30, 0.75), SIMD3(0.15, 0.20, 0.45))
        }
    }

    /// Worlds whose floor is open water: gaze ripples spread where you look down.
    var hasWaterFloor: Bool { self == .alpineDawn || self == .tropicalLagoon }

    /// Window-glass tint while immersed: (ambient 0…2, warmth −1 cool … +1 warm).
    var glassLight: (ambient: Float, warmth: Float) {
        switch self {
        case .alpineDawn: return (0.70, 0.55)
        case .desertNight: return (0.32, -0.55)
        case .aboveClouds: return (0.95, 0.75)
        case .tropicalLagoon: return (1.20, 0.10)
        case .imax: return (0.45, 0.10)
        case .rainyNeon: return (0.45, -0.30)
        }
    }

    /// Key light of the world (linear colour, lux, direction as elevation / azimuth from the world's front).
    var keyLight: (color: SIMD3<Float>, lux: Float, elevation: Float, azimuth: Float) {
        switch self {
        case .alpineDawn: return (SIMD3(1.00, 0.66, 0.50), 1600, 0.07, 0.0)
        case .desertNight: return (SIMD3(0.55, 0.65, 1.00), 380, 0.75, 2.2)
        case .aboveClouds: return (SIMD3(1.00, 0.80, 0.52), 2000, 0.13, 0.35)
        case .tropicalLagoon: return (SIMD3(1.00, 0.97, 0.90), 2600, 0.95, -0.6)
        case .imax: return (SIMD3(0.80, 0.80, 0.85), 400, 0.05, 0.0)
        case .rainyNeon: return (SIMD3(0.90, 0.35, 0.90), 520, 0.10, 0.5)
        }
    }
}

/// Owns the 360° world, the Immersion Dial value (0 % = your real room through the camera,
/// 100 % = fully virtual) and the per-frame state the scene renderer needs.
///
/// Progressive immersion: the world opens as a soft-edged portal in front of you (anchored to the heading you
/// had when it appeared) that widens with the dial until it wraps all around at 100 %.
@MainActor
@Observable
final class ImmersiveEnvironmentManager {
    private(set) var current: ImmersiveEnvironment?
    /// Dial target 0…1 (what the user asked for).
    private(set) var immersionTarget: Float = 0

    @ObservationIgnored private(set) var immersion: Float = 0          // smoothed, drives rendering
    /// Ambilight samples (linear RGB) of the watched window: left edge, centre, right edge.
    @ObservationIgnored private var ambientLeft = SIMD3<Float>(0.1, 0.1, 0.12)
    @ObservationIgnored private var ambientCenter = SIMD3<Float>(0.1, 0.1, 0.12)
    @ObservationIgnored private var ambientRight = SIMD3<Float>(0.1, 0.1, 0.12)
    @ObservationIgnored private var rippleWorld = SIMD3<Float>.zero
    @ObservationIgnored private var rippleStart: CFTimeInterval = -100
    @ObservationIgnored private var lastRippleTime: CFTimeInterval = 0
    /// World heading: the sphere's front (−Z) faces where the viewer looked when the world appeared.
    @ObservationIgnored private var heading = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    @ObservationIgnored private var headingWorld: ImmersiveEnvironment?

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
            pending = nil
            current = environment
            if immersionTarget < 0.05 { immersionTarget = 0.85 }
        }
    }

    /// Selects `environment` at an exact immersion (workspace restore).
    func select(_ environment: ImmersiveEnvironment?, immersion value: Float) {
        select(environment)
        guard environment != nil else { return }
        if pending != nil { resumeTarget = value.clamped(to: 0.05...1) } else { setImmersion(value) }
    }

    /// Per-world light colour influence on window glass (blended in by the immersion level).
    var lightingInfluence: (ambient: Float, warmth: Float, weight: Float) {
        let weight = clamp(immersion * 1.3, 0, 1)
        guard let world = current else { return (1, 0, 0) }
        if world == .imax {
            let luminance = simd_dot(ambientCenter, SIMD3<Float>(0.2126, 0.7152, 0.0722))
            return (clamp(0.25 + luminance * 2.2, 0.2, 1.4), 0.1, weight)
        }
        let glass = world.glassLight
        return (glass.ambient, glass.warmth, weight)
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
        if current == nil && immersionTarget > 0 { current = .alpineDawn }
    }

    func nudgeImmersion(by delta: Float) {
        setImmersion(immersionTarget + delta)
    }

    /// Cycles to the next world (wraps to "off").
    func cycle() {
        guard let c = current else { select(.alpineDawn); return }
        select(ImmersiveEnvironment(rawValue: c.rawValue + 1))
    }

    func update(dt: Float, now: CFTimeInterval, viewer: SIMD3<Float>, viewerForward: SIMD3<Float>,
                windows: [SpatialWindow], focusedID: UUID?, pointerRay: Ray) -> EnvironmentState {
        immersion += (immersionTarget - immersion) * smoothingFactor(rate: 3.2, dt: dt)
        if immersion < 0.0005 && immersionTarget == 0 { immersion = 0 }
        if let next = pending, immersion < 0.04 {
            current = next
            pending = nil
            immersionTarget = resumeTarget
        }
        // A newly shown world opens in front of the viewer.
        if current != headingWorld {
            headingWorld = current
            let f = SIMD3<Float>(viewerForward.x, 0, viewerForward.z)
            heading = simd_length(f) > 1e-3 ? yawFacing(-simd_normalize(f)) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        }

        // Ambilight: follow the edge / centre colours of the window being watched (cinema screen first).
        let source = windows.first { $0.isCinema } ?? windows.first { $0.id == focusedID } ?? windows.last
        let sample = source?.content.texture.ambilight ?? AmbilightSample.dark
        let k = smoothingFactor(rate: 3, dt: dt)
        ambientLeft += (sample.left * 1.7 - ambientLeft) * k
        ambientCenter += (sample.center * 1.7 - ambientCenter) * k
        ambientRight += (sample.right * 1.7 - ambientRight) * k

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

        // Key light (world space): direction from the world's front, colour / strength per world.
        var lightColor = SIMD3<Float>(1, 1, 1)
        var lightLux: Float = 0
        var lightDirection = SIMD3<Float>(0, -1, 0)
        if let world = current {
            let key = world.keyLight
            lightColor = key.color
            lightLux = key.lux
            if world == .imax {
                // The screen lights the hall: colour and strength follow the picture.
                let c = ambientCenter
                let luminance = simd_dot(c, SIMD3<Float>(0.2126, 0.7152, 0.0722))
                lightColor = simd_normalize(c + SIMD3<Float>(repeating: 0.05)) * 1.6
                lightLux = 250 + min(luminance, 1) * 1800
            } else if world == .rainyNeon {
                // Slow neon cycle between magenta and cyan signs.
                let s = Float(0.5 + 0.5 * sin(now * 0.35))
                lightColor = simd_mix(SIMD3<Float>(0.95, 0.30, 0.85), SIMD3<Float>(0.25, 0.85, 1.0), SIMD3<Float>(repeating: s))
            }
            // Light travels from the source toward the viewer.
            let toSource = heading.act(SIMD3<Float>(sinf(key.azimuth) * cosf(key.elevation), sinf(key.elevation),
                                                    -cosf(key.azimuth) * cosf(key.elevation)))
            lightDirection = -toSource
        }

        let packed = current == .imax
            ? SIMD3<Float>(Self.pack(ambientLeft), Self.pack(ambientCenter), Self.pack(ambientRight))
            : .zero
        return EnvironmentState(
            id: current?.rawValue,
            immersion: immersion,
            ambient: ambientCenter,
            packedAmbilight: packed,
            heading: heading,
            viewer: viewer,
            floorY: floorY,
            rippleCenter: SIMD2<Float>(rippleWorld.x - viewer.x, rippleWorld.z - viewer.z),
            rippleAge: Float(now - rippleStart),
            waterFloor: current?.hasWaterFloor ?? false,
            lightColor: lightColor,
            lightLux: lightLux,
            lightDirection: lightDirection)
    }

    /// Packs a linear 0…1 colour into one float as an exact 24-bit integer (8 bits per channel), so three
    /// colours fit in the shader's `custom_parameter().xyz`. Unpacked by `unpackColor` in Environments.metal.
    static func pack(_ c: SIMD3<Float>) -> Float {
        let r = UInt32((clamp(c.x, 0, 1) * 255).rounded())
        let g = UInt32((clamp(c.y, 0, 1) * 255).rounded())
        let b = UInt32((clamp(c.z, 0, 1) * 255).rounded())
        return Float(r | (g << 8) | (b << 16))
    }
}
