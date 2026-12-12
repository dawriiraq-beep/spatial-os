import CoreGraphics
import RealityKit
import simd

/// Shape of a window panel in its local space (meters, panel centre at the origin, facing +Z).
/// `curved` is a section of a cylinder whose axis passes through (0, *, radius), so a viewer standing
/// at the axis is equidistant from every point of the screen (IMAX-style cinema).
enum WindowGeometry: Equatable, Sendable {
    case flat(width: Float, height: Float)
    case curved(width: Float, height: Float, radius: Float)

    var width: Float {
        switch self { case .flat(let w, _), .curved(let w, _, _): return w }
    }

    var height: Float {
        switch self { case .flat(_, let h), .curved(_, let h, _): return h }
    }

    var aspect: Float { width / max(height, 0.0001) }

    var isCurved: Bool {
        if case .curved = self { return true }
        return false
    }

    // MARK: Mesh

    @MainActor
    func makeMesh() throws -> MeshResource {
        let columns: Int
        switch self {
        case .flat: columns = 1
        case .curved: columns = 96
        }
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity((columns + 1) * 2)

        for i in 0...columns {
            let u = Float(i) / Float(columns)
            let x: Float
            let z: Float
            var normal = SIMD3<Float>(0, 0, 1)
            switch self {
            case .flat(let w, _):
                x = (u - 0.5) * w
                z = 0
            case .curved(let w, _, let r):
                let theta = (u - 0.5) * (w / r)
                x = r * sinf(theta)
                z = r * (1 - cosf(theta))
                normal = SIMD3<Float>(-sinf(theta), 0, cosf(theta))
            }
            let halfH = height / 2
            // bottom vertex (v = 0), then top vertex (v = 1)
            positions.append(SIMD3<Float>(x, -halfH, z))
            normals.append(normal)
            uvs.append(SIMD2<Float>(u, 0))
            positions.append(SIMD3<Float>(x, halfH, z))
            normals.append(normal)
            uvs.append(SIMD2<Float>(u, 1))
        }
        for i in 0..<columns {
            let bl = UInt32(i * 2), tl = bl + 1, br = bl + 2, tr = bl + 3
            indices.append(contentsOf: [bl, br, tr, bl, tr, tl])
        }

        var descriptor = MeshDescriptor(name: "SpatialWindowPanel")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(uvs)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    // MARK: Ray intersection (window-local space)

    struct LocalHit: Sendable {
        var t: Float
        var u: Float   // 0 left … 1 right
        var v: Float   // 0 top … 1 bottom
    }

    func intersect(origin o: SIMD3<Float>, direction d: SIMD3<Float>) -> LocalHit? {
        switch self {
        case .flat(let w, let h):
            return Self.intersectPlane(origin: o, direction: d, width: w, height: h)
        case .curved(let w, let h, let r):
            let a = d.x * d.x + d.z * d.z
            guard a > 1e-9 else { return nil }
            let oz = o.z - r
            let b = 2 * (o.x * d.x + oz * d.z)
            let c = o.x * o.x + oz * oz - r * r
            let disc = b * b - 4 * a * c
            guard disc >= 0 else { return nil }
            let root = sqrtf(disc)
            let thetaMax = w / r
            for t in [(-b - root) / (2 * a), (-b + root) / (2 * a)].sorted() where t > 0 {
                let p = o + d * t
                let theta = atan2f(p.x, r - p.z)
                guard abs(theta) <= thetaMax / 2, abs(p.y) <= h / 2, (r - p.z) > 0 else { continue }
                return LocalHit(t: t, u: theta / thetaMax + 0.5, v: 0.5 - p.y / h)
            }
            return nil
        }
    }

    static func intersectPlane(origin o: SIMD3<Float>, direction d: SIMD3<Float>,
                               width w: Float, height h: Float) -> LocalHit? {
        guard abs(d.z) > 1e-6 else { return nil }
        let t = -o.z / d.z
        guard t > 0 else { return nil }
        let p = o + d * t
        guard abs(p.x) <= w / 2, abs(p.y) <= h / 2 else { return nil }
        return LocalHit(t: t, u: p.x / w + 0.5, v: 0.5 - p.y / h)
    }
}

/// Layout of the floating glass control bar that hangs below every window.
enum ControlBarLayout {
    static let width: Float = 0.90
    static let height: Float = 0.09
    static let gap: Float = 0.05
    /// Fraction of the bar (from the left) reserved for the title.
    static let titleFraction: Float = 0.27
    static let slotsStart: Float = 0.29
    static let slotsEnd: Float = 0.985
    static let pixelSize = CGSize(width: 1800, height: 180)
    static let grabWidth: Float = 0.34
    static let grabHeight: Float = 0.026
    static let grabHitWidth: Float = 0.75
    static let grabHitHeight: Float = 0.10

    static func slotIndex(forU u: Float, count: Int) -> Int? {
        guard count > 0, u >= slotsStart, u <= slotsEnd else { return nil }
        let rel = (u - slotsStart) / (slotsEnd - slotsStart)
        return min(Int(rel * Float(count)), count - 1)
    }
}
