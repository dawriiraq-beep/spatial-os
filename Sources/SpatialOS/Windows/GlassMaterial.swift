import CoreGraphics
import Metal
import RealityKit
import simd
import UIKit

enum GlassMaterialError: Error {
    case shaderLibraryUnavailable
}

/// Builds the RealityKit custom materials backed by `GlassShader.metal`.
@MainActor
enum GlassMaterial {
    private static func library() throws -> MTLLibrary {
        guard let lib = MetalContext.library else { throw GlassMaterialError.shaderLibraryUnavailable }
        return lib
    }

    /// Glass panel (mode 0) or floating control bar (`barMode`) showing `texture`.
    static func make(texture: TextureResource, aspect: Float, barMode: Bool) throws -> CustomMaterial {
        let shader = CustomMaterial.SurfaceShader(named: "glassSurface", in: try library())
        var material = try CustomMaterial(surfaceShader: shader, lightingModel: .lit)
        material.blending = .transparent(opacity: 1.0)
        material.faceCulling = .none
        material.custom.texture = .init(texture)
        material.custom.value = parameters(focus: 0, ambient: 1, warmth: 0, aspect: aspect, barMode: barMode)
        return material
    }

    private static var cachedWhite: TextureResource?

    /// 8×8 opaque white texture (grab pill).
    static func whiteTexture() throws -> TextureResource {
        if let t = cachedWhite { return t }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw GlassMaterialError.shaderLibraryUnavailable
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let image = ctx.makeImage() else { throw GlassMaterialError.shaderLibraryUnavailable }
        let texture = try TextureResource(image: image, withName: nil, options: .init(semantic: .raw))
        cachedWhite = texture
        return texture
    }

    static func makeReticle() throws -> CustomMaterial {
        let shader = CustomMaterial.SurfaceShader(named: "reticleSurface", in: try library())
        var material = try CustomMaterial(surfaceShader: shader, lightingModel: .lit)
        material.blending = .transparent(opacity: 1.0)
        material.faceCulling = .none
        material.custom.value = SIMD4<Float>(0, 0, 0, 0)
        return material
    }

    /// Frosted floating panel (VR control center, answer card). `opacity` fades the whole panel.
    static func makePanel(texture: TextureResource, aspect: Float, cornerRadius: Float = 0) throws -> CustomMaterial {
        var material = try make(texture: texture, aspect: aspect, barMode: true)
        material.custom.value = panelParameters(glow: 0, opacity: 0, aspect: aspect, cornerRadius: cornerRadius)
        return material
    }

    /// `cornerRadius` is in panel-height units (0 = default 0.06, 0.5 = capsule).
    static func panelParameters(glow: Float, opacity: Float, aspect: Float, cornerRadius: Float = 0) -> SIMD4<Float> {
        SIMD4<Float>(glow, opacity, cornerRadius, 100 + aspect)
    }

    /// Clear, low-roughness glass for the extruded window slab: clear-coated, slightly metallic so the
    /// edges pick up the room's environment probes, mostly transparent.
    static func makeSlab() -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: UIColor(red: 0.80, green: 0.88, blue: 0.97, alpha: 1))
        material.roughness = 0.06
        material.metallic = 0.6
        material.specular = 1.0
        material.clearcoat = 1.0
        material.clearcoatRoughness = 0.04
        material.blending = .transparent(opacity: 0.45)
        material.faceCulling = .none
        return material
    }

    static func makeEnvironment() throws -> CustomMaterial {
        let shader = CustomMaterial.SurfaceShader(named: "environmentSurface", in: try library())
        var material = try CustomMaterial(surfaceShader: shader, lightingModel: .lit)
        material.blending = .transparent(opacity: 1.0)
        material.faceCulling = .none
        material.custom.value = SIMD4<Float>(0, 0, 0, 0)
        return material
    }

    static func makeRipple() throws -> CustomMaterial {
        let shader = CustomMaterial.SurfaceShader(named: "rippleSurface", in: try library())
        var material = try CustomMaterial(surfaceShader: shader, lightingModel: .lit)
        material.blending = .transparent(opacity: 1.0)
        material.faceCulling = .none
        material.custom.value = SIMD4<Float>(0, 0, 99, 0)
        return material
    }

    static func parameters(focus: Float, ambient: Float, warmth: Float, aspect: Float, barMode: Bool) -> SIMD4<Float> {
        SIMD4<Float>(focus, ambient, warmth, barMode ? -aspect : aspect)
    }
}

/// Room lighting derived from the ARKit light estimate.
struct RoomLighting: Equatable, Sendable {
    /// 0…2 (1 = typical indoor 1000 lumens).
    var ambient: Float = 1
    /// -1 (cool) … +1 (warm).
    var warmth: Float = 0

    init(ambient: Float = 1, warmth: Float = 0) {
        self.ambient = ambient
        self.warmth = warmth
    }

    init(intensityLumens: Float, kelvin: Float) {
        ambient = clamp(intensityLumens / 1000, 0.05, 2)
        warmth = clamp((6500 - kelvin) / 3500, -1, 1)
    }
}
