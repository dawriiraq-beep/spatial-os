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

/// Box that lets non-Sendable CoreFoundation / ARKit references cross isolation boundaries
/// where the surrounding code guarantees exclusive access.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
