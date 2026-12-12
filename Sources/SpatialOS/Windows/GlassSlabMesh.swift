import RealityKit
import simd

/// Extruded rounded-rectangle glass slab that gives every flat window real thickness. The side walls follow
/// exactly the rounded silhouette drawn by `glassSurface` (corner radius = 0.075 × height) and a back cap
/// closes the volume, so the window reads as a solid pane of glass from any angle and its edges catch the
/// ARKit environment probes.
enum GlassSlabMesh {
    /// Thickness of the pane behind the content surface (metres).
    static let depth: Float = 0.016
    /// Corner radius as a fraction of the window height (matches `GlassShader.metal`).
    static let cornerFraction: Float = 0.075
    private static let segmentsPerCorner = 10

    @MainActor
    static func make(width: Float, height: Float) throws -> MeshResource {
        // A hair inside the antialiased glass edge so the rim never peeks past the silhouette.
        let inset: Float = 0.0008
        let w = max(width - inset * 2, 0.02)
        let h = max(height - inset * 2, 0.02)
        let r = max(min(cornerFraction * height, min(w, h) * 0.5 - 0.0005), 0.001)

        // Rounded outline, counter-clockwise seen from the front (+Z), with outward normals.
        let centers: [SIMD2<Float>] = [
            SIMD2<Float>(w / 2 - r, h / 2 - r),
            SIMD2<Float>(-w / 2 + r, h / 2 - r),
            SIMD2<Float>(-w / 2 + r, -h / 2 + r),
            SIMD2<Float>(w / 2 - r, -h / 2 + r)
        ]
        var outline: [SIMD2<Float>] = []
        var outward: [SIMD2<Float>] = []
        for (corner, center) in centers.enumerated() {
            let start = Float(corner) * Float.pi / 2
            for step in 0...segmentsPerCorner {
                let angle = start + Float(step) / Float(segmentsPerCorner) * Float.pi / 2
                let n = SIMD2<Float>(cosf(angle), sinf(angle))
                outline.append(center + n * r)
                outward.append(n)
            }
        }

        let zFront: Float = -0.0012
        let zBack: Float = -depth
        let count = outline.count
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity(count * 3 + 1)
        normals.reserveCapacity(count * 3 + 1)
        indices.reserveCapacity(count * 9)

        // Side walls (smooth normals around the rim).
        for i in 0..<count {
            let p = outline[i]
            let n = SIMD3<Float>(outward[i].x, outward[i].y, 0)
            positions.append(SIMD3<Float>(p.x, p.y, zFront))
            normals.append(n)
            positions.append(SIMD3<Float>(p.x, p.y, zBack))
            normals.append(n)
        }
        for i in 0..<count {
            let j = (i + 1) % count
            let f0 = UInt32(i * 2)
            let b0 = f0 + 1
            let f1 = UInt32(j * 2)
            let b1 = f1 + 1
            indices.append(contentsOf: [f0, b0, b1, f0, b1, f1])
        }

        // Back cap (triangle fan).
        let centerIndex = UInt32(positions.count)
        positions.append(SIMD3<Float>(0, 0, zBack))
        normals.append(SIMD3<Float>(0, 0, -1))
        let capStart = UInt32(positions.count)
        for p in outline {
            positions.append(SIMD3<Float>(p.x, p.y, zBack))
            normals.append(SIMD3<Float>(0, 0, -1))
        }
        for i in 0..<count {
            let j = (i + 1) % count
            indices.append(contentsOf: [centerIndex, capStart + UInt32(j), capStart + UInt32(i)])
        }

        var descriptor = MeshDescriptor(name: "SpatialGlassSlab")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }
}
