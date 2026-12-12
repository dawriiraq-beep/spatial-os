import simd
import Foundation

/// A world-space ray with a normalized direction.
struct Ray: Sendable {
    var origin: SIMD3<Float>
    var direction: SIMD3<Float>

    init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        let len = simd_length(direction)
        self.direction = len > 1e-6 ? direction / len : SIMD3<Float>(0, 0, -1)
    }

    func point(at t: Float) -> SIMD3<Float> { origin + direction * t }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3<Float>(x, y, z) }
}

extension simd_float4x4 {
    var translation: SIMD3<Float> { columns.3.xyz }

    /// Camera forward vector (-Z) in world space.
    var forward: SIMD3<Float> { simd_normalize(-columns.2.xyz) }
    var up: SIMD3<Float> { simd_normalize(columns.1.xyz) }
    var right: SIMD3<Float> { simd_normalize(columns.0.xyz) }

    init(translation t: SIMD3<Float>, rotation r: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) {
        var m = simd_float4x4(r)
        m.columns.3 = SIMD4<Float>(t, 1)
        self = m
    }
}

@inline(__always) func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

@inline(__always) func lerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

@inline(__always) func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }

/// Frame-rate independent exponential smoothing factor.
@inline(__always) func smoothingFactor(rate: Float, dt: Float) -> Float { 1 - expf(-rate * dt) }

/// Rotation about +Y so that local +Z points along `toward` (projected on the horizontal plane).
func yawFacing(_ toward: SIMD3<Float>) -> simd_quatf {
    let flat = SIMD3<Float>(toward.x, 0, toward.z)
    guard simd_length(flat) > 1e-4 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
    let angle = atan2f(flat.x, flat.z)
    return simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
}

/// Strips pitch and roll from `q`, keeping only its heading (rotation about world +Y). The heading is read
/// from the rotated +Z axis, or from the rotated +X axis when +Z points (almost) straight up or down.
func yawOnly(_ q: simd_quatf) -> simd_quatf {
    let z = q.act(SIMD3<Float>(0, 0, 1))
    if z.x * z.x + z.z * z.z > 1e-4 { return yawFacing(z) }
    let x = q.act(SIMD3<Float>(1, 0, 0))
    // +X is −90° of yaw away from +Z: heading of +Z = heading of +X rotated by +90° about Y.
    return yawFacing(SIMD3<Float>(-x.z, 0, x.x))
}

/// Box that lets non-Sendable CoreFoundation / ARKit references cross isolation boundaries
/// where the surrounding code guarantees exclusive access.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// Orientation that makes a panel's +Z axis point from `position` toward `target`, keeping +Y up.
func faceRotation(from position: SIMD3<Float>, toward target: SIMD3<Float>) -> simd_quatf {
    let delta = target - position
    guard simd_length(delta) > 1e-4 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
    let z = simd_normalize(delta)
    var x = simd_cross(SIMD3<Float>(0, 1, 0), z)
    if simd_length(x) < 1e-4 { x = SIMD3<Float>(1, 0, 0) }
    x = simd_normalize(x)
    let y = simd_cross(z, x)
    return simd_quatf(simd_float3x3(columns: (x, y, z)))
}

/// Critically damped spring ("smooth damp"): reaches `target` without overshoot or jitter.
func smoothDamp(_ current: SIMD3<Float>, _ target: SIMD3<Float>, velocity: inout SIMD3<Float>,
                smoothTime: Float, dt: Float) -> SIMD3<Float> {
    let omega = 2 / max(smoothTime, 0.0001)
    let x = omega * dt
    let decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
    let change = current - target
    let temp = (velocity + omega * change) * dt
    velocity = (velocity - omega * temp) * decay
    return target + (change + temp) * decay
}

/// Damped spring (stiffness from `frequency` in Hz, `dampingRatio` < 1 gives a soft elastic settle).
/// Semi-implicit Euler, sub-stepped at 240 Hz so it stays stable at any frame time.
func springStep(_ current: SIMD3<Float>, _ target: SIMD3<Float>, velocity: inout SIMD3<Float>,
                frequency: Float, dampingRatio: Float, dt: Float) -> SIMD3<Float> {
    let omega = 2 * Float.pi * frequency
    let stiffness = omega * omega
    let damping = 2 * dampingRatio * omega
    var x = current
    var v = velocity
    var remaining = max(dt, 0)
    let maxStep: Float = 1.0 / 240.0
    while remaining > 1e-6 {
        let h = min(remaining, maxStep)
        v += ((target - x) * stiffness - v * damping) * h
        x += v * h
        remaining -= h
    }
    velocity = v
    return x
}

/// Camera rotation looking along `forward` with zero roll: the horizon stays level and +Y stays up, so
/// windows and panels are always perfectly upright in front of the eyes. `right` is only used when
/// looking straight up or down, where the heading is otherwise undefined.
func levelCameraRotation(forward: SIMD3<Float>, right: SIMD3<Float>) -> simd_quatf {
    let f = simd_length(forward) > 1e-5 ? simd_normalize(forward) : SIMD3<Float>(0, 0, -1)
    let z = -f
    var x = simd_cross(SIMD3<Float>(0, 1, 0), z)
    if simd_length(x) < 1e-4 { x = SIMD3<Float>(right.x, 0, right.z) }
    if simd_length(x) < 1e-4 { x = SIMD3<Float>(1, 0, 0) }
    x = simd_normalize(x)
    let y = simd_cross(z, x)
    return simd_quatf(simd_float3x3(columns: (x, y, z)))
}

func smoothDamp(_ current: Float, _ target: Float, velocity: inout Float, smoothTime: Float, dt: Float) -> Float {
    let omega = 2 / max(smoothTime, 0.0001)
    let x = omega * dt
    let decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
    let change = current - target
    let temp = (velocity + omega * change) * dt
    velocity = (velocity - omega * temp) * decay
    return target + (change + temp) * decay
}
