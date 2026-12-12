import RealityKit
import simd
import UIKit

/// A floating glass panel in the room (VR control center, assistant answer card).
struct PanelButton: Sendable, Hashable {
    let id: String
    /// Normalized rect, origin top-left.
    let rect: CGRect
}

@MainActor
final class SpatialPanel {
    let id: String
    let size: SIMD2<Float>
    /// Flat, or a cylinder section wrapped around the viewer (curved glass keyboard).
    let geometry: WindowGeometry
    /// Minimum seconds between artwork re-renders (keyboards need quick hover feedback).
    var minRenderInterval: CFTimeInterval = 0.2
    var position = SIMD3<Float>.zero
    var orientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// 0…1 fade; panels below 0.3 are not interactive.
    var opacity: Float = 0
    var hoverGlow: Float = 0
    private(set) var resource: TextureResource?
    private(set) var buttons: [PanelButton] = []
    private(set) var revision = 0

    init(id: String, size: SIMD2<Float>, curvedRadius: Float? = nil) {
        self.id = id
        self.size = size
        if let r = curvedRadius {
            geometry = .curved(width: size.x, height: size.y, radius: r)
        } else {
            geometry = .flat(width: size.x, height: size.y)
        }
    }

    func setArtwork(_ resource: TextureResource, buttons: [PanelButton]) {
        self.resource = resource
        self.buttons = buttons
        revision += 1
    }

    var aspect: Float { size.x / size.y }

    func hit(_ ray: Ray) -> (distance: Float, u: Float, v: Float)? {
        guard opacity > 0.3 else { return nil }
        let inv = simd_inverse(orientation)
        let o = inv.act(ray.origin - position)
        let d = inv.act(ray.direction)
        guard let h = geometry.intersect(origin: o, direction: d) else { return nil }
        return (h.t, h.u, h.v)
    }

    func button(atU u: Float, v: Float) -> PanelButton? {
        let point = CGPoint(x: CGFloat(u), y: CGFloat(v))
        return buttons.first { $0.rect.contains(point) }
    }
}

@MainActor
final class PanelVisual {
    let root = Entity()
    private let surface = ModelEntity()
    private var material: CustomMaterial
    private var appliedRevision = -1
    private var appliedParams = SIMD4<Float>(repeating: -999)

    init(panel: SpatialPanel, sortGroup: ModelSortGroup) throws {
        // The first artwork may not exist yet; a 1×1 live texture stands in until it does.
        let placeholder = try LiveTexture(width: 16, height: 16)
        material = try GlassMaterial.makePanel(texture: placeholder.resource, aspect: panel.aspect)
        surface.model = ModelComponent(
            mesh: try panel.geometry.makeMesh(),
            materials: [material])
        surface.components.set(ModelSortGroupComponent(group: sortGroup, order: 20))
        root.addChild(surface)
        root.isEnabled = false
    }

    func sync(panel: SpatialPanel) {
        let visible = panel.opacity > 0.01 && panel.resource != nil
        root.isEnabled = visible
        guard visible else { return }
        root.transform = Transform(scale: .one, rotation: panel.orientation, translation: panel.position)
        if panel.revision != appliedRevision, let resource = panel.resource {
            appliedRevision = panel.revision
            material.custom.texture = .init(resource)
            appliedParams = SIMD4<Float>(repeating: -999)
        }
        let params = GlassMaterial.panelParameters(glow: panel.hoverGlow, opacity: panel.opacity, aspect: panel.aspect)
        if abs(params.x - appliedParams.x) > 0.004 || abs(params.y - appliedParams.y) > 0.004 || params.w != appliedParams.w {
            appliedParams = params
            material.custom.value = params
        }
        surface.model?.materials = [material]
    }
}

/// Inside-out sphere (360° world) plus an interactive pond-ripple floor for the zen garden.
@MainActor
final class EnvironmentVisual {
    let sphere = ModelEntity()
    let ground = ModelEntity()
    private var sphereMaterial: CustomMaterial?
    private var groundMaterial: CustomMaterial?
    private var lastSphere = SIMD4<Float>(repeating: -999)
    private var lastGround = SIMD4<Float>(repeating: -999)

    init(sortGroup: ModelSortGroup) {
        if let m = try? GlassMaterial.makeEnvironment() {
            sphereMaterial = m
            sphere.model = ModelComponent(mesh: MeshResource.generateSphere(radius: 40), materials: [m])
        }
        if let m = try? GlassMaterial.makeRipple() {
            groundMaterial = m
            ground.model = ModelComponent(mesh: MeshResource.generatePlane(width: 60, depth: 60), materials: [m])
        }
        sphere.components.set(ModelSortGroupComponent(group: sortGroup, order: -100))
        ground.components.set(ModelSortGroupComponent(group: sortGroup, order: -90))
        sphere.isEnabled = false
        ground.isEnabled = false
    }

    func sync(_ state: EnvironmentState) {
        let active = state.id != nil && state.immersion > 0.003 && sphereMaterial != nil
        sphere.isEnabled = active
        let showGround = active && state.id == 3 && groundMaterial != nil
        ground.isEnabled = showGround
        guard active, let id = state.id else { return }

        sphere.position = state.viewer
        let sphereParams = SIMD4<Float>(state.ambient.x, state.ambient.y, state.ambient.z,
                                        Float(id) * 2 + state.immersion)
        if var m = sphereMaterial,
           simd_length(sphereParams - lastSphere) > 0.004 {
            lastSphere = sphereParams
            m.custom.value = sphereParams
            sphereMaterial = m
            sphere.model?.materials = [m]
        }

        if showGround, var g = groundMaterial {
            ground.position = SIMD3<Float>(state.viewer.x, state.floorY, state.viewer.z)
            let params = SIMD4<Float>(state.rippleCenter.x, state.rippleCenter.y, state.rippleAge, state.immersion)
            if simd_length(params - lastGround) > 0.002 {
                lastGround = params
                g.custom.value = params
                groundMaterial = g
                ground.model?.materials = [g]
            }
        }
    }
}
