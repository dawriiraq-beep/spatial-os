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
    /// Glass corner radius in panel-height units (0 = default, 0.5 = capsule).
    var cornerRadius: Float = 0
    var position = SIMD3<Float>.zero
    var orientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// Uniform scale (hover lift of Home View icons); hit testing accounts for it.
    var scale: Float = 1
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
        let s = max(scale, 0.01)
        // Scaling origin and direction alike keeps t in world units.
        let o = inv.act(ray.origin - position) / s
        let d = inv.act(ray.direction) / s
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
        // The first artwork may not exist yet; a shared cached texture stands in (the panel stays hidden until
        // its artwork arrives, so it is never seen). No per-panel DrawableQueue.
        let placeholder = try GlassMaterial.whiteTexture()
        material = try GlassMaterial.makePanel(texture: placeholder, aspect: panel.aspect,
                                               cornerRadius: panel.cornerRadius)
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
        root.transform = Transform(scale: SIMD3<Float>(repeating: panel.scale), rotation: panel.orientation,
                                   translation: panel.position)
        if panel.revision != appliedRevision, let resource = panel.resource {
            appliedRevision = panel.revision
            material.custom.texture = .init(resource)
            appliedParams = SIMD4<Float>(repeating: -999)
        }
        let params = GlassMaterial.panelParameters(glow: panel.hoverGlow, opacity: panel.opacity, aspect: panel.aspect,
                                                   cornerRadius: panel.cornerRadius)
        // Materials are only re-assigned when something changed (a RealityKit material swap every frame for
        // every panel in every eye was a measurable main-thread cost).
        if abs(params.x - appliedParams.x) > 0.004 || abs(params.y - appliedParams.y) > 0.004
            || params.z != appliedParams.z || params.w != appliedParams.w {
            appliedParams = params
            material.custom.value = params
            surface.model?.materials = [material]
        }
    }
}

/// Inside-out sphere (360° environment), an interactive ripple floor for the water environments, floating 3D
/// particles and the environment's key light (sun, moon, lamps).
@MainActor
final class EnvironmentVisual {
    let sphere = ModelEntity()
    let ground = ModelEntity()
    private var sphereMaterial: CustomMaterial?
    private var groundMaterial: CustomMaterial?
    /// Floating 3D particles (pollen, embers, spray, sparkles, dust motes) around the viewer.
    let particles = Entity()
    /// Key light: lights the window glass slabs and every lit material in the colour of the world.
    let light = DirectionalLight()
    private var particleWorld: Int?
    private var lastSphere = SIMD4<Float>(repeating: -999)
    private var lastGround = SIMD4<Float>(repeating: -999)
    private var lastLight = SIMD4<Float>(repeating: -999)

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
        particles.isEnabled = false
        light.light.intensity = 0
        light.isEnabled = false
    }

    /// Particle preset per environment id (`ImmersiveEnvironment.rawValue`). The dark cinema never shows any.
    private func configureParticles(for id: Int) {
        var e = ParticleEmitterComponent()
        e.emitterShape = .box
        e.emitterShapeSize = SIMD3<Float>(9, 4, 9)
        e.speed = 0.04
        e.mainEmitter.lifeSpan = 7
        e.mainEmitter.blendMode = .additive
        e.mainEmitter.opacityCurve = .quickFadeInOut
        e.mainEmitter.spreadingAngle = .pi
        switch id {
        case ImmersiveEnvironment.lake.rawValue:            // golden pollen drifting in the first light
            e.mainEmitter.birthRate = 18
            e.mainEmitter.size = 0.012
            e.mainEmitter.color = .evolving(start: .single(UIColor(red: 1, green: 0.85, blue: 0.6, alpha: 1)),
                                            end: .single(UIColor(red: 1, green: 0.6, blue: 0.5, alpha: 0)))
            e.mainEmitter.acceleration = SIMD3<Float>(0.01, 0.006, 0)
        case ImmersiveEnvironment.starryNight.rawValue:     // warm embers rising from an unseen campfire
            e.mainEmitter.birthRate = 22
            e.mainEmitter.size = 0.014
            e.mainEmitter.lifeSpan = 5
            e.mainEmitter.color = .evolving(start: .single(UIColor(red: 1, green: 0.7, blue: 0.3, alpha: 1)),
                                            end: .single(UIColor(red: 1, green: 0.25, blue: 0.1, alpha: 0)))
            e.mainEmitter.acceleration = SIMD3<Float>(0, 0.05, 0)
        case ImmersiveEnvironment.beach.rawValue:           // sun glints and sea spray on the breeze
            e.mainEmitter.birthRate = 16
            e.mainEmitter.size = 0.011
            e.mainEmitter.color = .evolving(start: .single(UIColor(red: 0.9, green: 1, blue: 1, alpha: 1)),
                                            end: .single(UIColor(red: 0.5, green: 0.95, blue: 1, alpha: 0)))
            e.mainEmitter.acceleration = SIMD3<Float>(0.015, 0.004, 0)
        case ImmersiveEnvironment.seaSunrise.rawValue:      // golden sparkles in the low sun
            e.mainEmitter.birthRate = 24
            e.mainEmitter.size = 0.010
            e.mainEmitter.color = .evolving(start: .single(UIColor(red: 1, green: 0.85, blue: 0.6, alpha: 1)),
                                            end: .single(UIColor(red: 1, green: 0.6, blue: 0.35, alpha: 0)))
            e.mainEmitter.acceleration = SIMD3<Float>(0.02, 0, 0)
        default:                                            // luxury lounge: warm dust motes in the lamp light
            e.mainEmitter.birthRate = 14
            e.mainEmitter.size = 0.009
            e.mainEmitter.color = .evolving(start: .single(UIColor(red: 1, green: 0.88, blue: 0.7, alpha: 0.9)),
                                            end: .single(UIColor(red: 1, green: 0.7, blue: 0.45, alpha: 0)))
            e.mainEmitter.acceleration = SIMD3<Float>(0, 0.008, 0)
        }
        particles.components.set(e)
        particleWorld = id
    }

    func sync(_ state: EnvironmentState) {
        let active = state.id != nil && state.immersion > 0.003 && sphereMaterial != nil
        sphere.isEnabled = active
        let showParticles = active && state.particlesAllowed && state.immersion > 0.1
            && ThermalGovernor.shared.particlesEnabled
        particles.isEnabled = showParticles
        if showParticles, let id = state.id {
            if particleWorld != id { configureParticles(for: id) }
            particles.position = SIMD3<Float>(state.viewer.x, state.viewer.y + 0.3, state.viewer.z)
        }
        let showGround = active && state.waterFloor && groundMaterial != nil
        ground.isEnabled = showGround
        syncLight(state, active: active)
        guard active, let id = state.id else { return }

        sphere.position = state.viewer
        sphere.orientation = state.heading
        // w: id * 2 + immersion (x, y, z unused).
        let sphereParams = SIMD4<Float>(0, 0, 0, Float(id) * 2 + state.immersion)
        if var m = sphereMaterial, abs(sphereParams.w - lastSphere.w) > 0.002 {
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

    /// Fades the environment's key light in with the immersion level.
    private func syncLight(_ state: EnvironmentState, active: Bool) {
        let lux = active ? state.lightLux * min(state.immersion * 1.2, 1) : 0
        light.isEnabled = lux > 1
        guard light.isEnabled else { return }
        let c = state.lightColor
        let key = SIMD4<Float>(c.x, c.y, c.z, lux)
        if simd_length(key - lastLight) > 0.01 * max(lux, 1) || abs(key.w - lastLight.w) > 4 {
            lastLight = key
            light.light.color = UIColor(red: CGFloat(clamp(c.x, 0, 1)), green: CGFloat(clamp(c.y, 0, 1)),
                                        blue: CGFloat(clamp(c.z, 0, 1)), alpha: 1)
            light.light.intensity = lux
        }
        let d = simd_length(state.lightDirection) > 1e-4 ? simd_normalize(state.lightDirection) : SIMD3<Float>(0, -1, 0)
        // A directional light shines along its local −Z.
        light.look(at: state.viewer + d, from: state.viewer, relativeTo: nil)
    }
}
