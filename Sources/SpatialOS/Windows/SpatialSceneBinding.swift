import RealityKit
import simd
import UIKit

/// Soft ring that follows the gaze / pointer hit point; shows dwell-click progress as a filling arc.
@MainActor
final class ReticleEntity {
    let entity = ModelEntity()
    private var material: CustomMaterial?
    private var lastPinch: Float = -1
    private var lastDwell: Float = -1
    private var lastHand: Float = -1

    init(sortGroup: ModelSortGroup) {
        let mesh = MeshResource.generatePlane(width: 0.05, height: 0.05)
        if let m = try? GlassMaterial.makeReticle() {
            material = m
            entity.model = ModelComponent(mesh: mesh, materials: [m])
        } else {
            var fallback = UnlitMaterial(color: UIColor(white: 1, alpha: 0.8))
            fallback.blending = .transparent(opacity: 0.8)
            entity.model = ModelComponent(mesh: mesh, materials: [fallback])
        }
        entity.components.set(ModelSortGroupComponent(group: sortGroup, order: 30))
        entity.isEnabled = false
    }

    /// `handCursor` draws the 3D air-hand cursor: a larger ring with a soft halo that tightens into a bright
    /// glowing ring while pinching.
    func update(point: SIMD3<Float>?, normalTowardViewer: SIMD3<Float>, viewer: SIMD3<Float>,
                pinch: Float, dwell: Float, sizeScale: Float, handCursor: Bool) {
        guard let point else {
            entity.isEnabled = false
            return
        }
        entity.isEnabled = true
        let distance = max(simd_length(viewer - point), 0.3)
        let position = point + normalTowardViewer * 0.006
        entity.position = position
        entity.scale = SIMD3<Float>(repeating: distance * 0.55 * sizeScale * (handCursor ? 1.35 : 1))
        entity.look(at: viewer, from: position, relativeTo: nil)
        let hand: Float = handCursor ? 1 : 0
        if var m = material, abs(pinch - lastPinch) > 0.01 || abs(dwell - lastDwell) > 0.004 || hand != lastHand {
            lastPinch = pinch
            lastDwell = dwell
            lastHand = hand
            m.custom.value = SIMD4<Float>(pinch, dwell, hand, 0)
            material = m
            entity.model?.materials = [m]
        }
    }
}

/// Large dark sphere around the viewer that dims the room / world while a window is in cinema mode.
@MainActor
final class CinemaDimmer {
    let entity = ModelEntity()
    private var material = PhysicallyBasedMaterial()
    private var applied: Float = -1

    init(sortGroup: ModelSortGroup) {
        material.baseColor = .init(tint: .black)
        material.roughness = 1.0
        material.metallic = 0.0
        material.specular = 0.0
        material.faceCulling = .none
        material.blending = .transparent(opacity: .init(floatLiteral: 0.0))
        entity.model = ModelComponent(mesh: MeshResource.generateSphere(radius: 24), materials: [material])
        // After the 360° world (-100 / -90), before every window and panel.
        entity.components.set(ModelSortGroupComponent(group: sortGroup, order: -80))
        entity.isEnabled = false
    }

    func update(dim: Float, viewer: SIMD3<Float>) {
        let value = clamp(dim, 0, 1) * 0.82
        entity.isEnabled = value > 0.005
        guard entity.isEnabled else { return }
        entity.position = viewer
        if abs(value - applied) > 0.01 {
            applied = value
            material.blending = .transparent(opacity: .init(floatLiteral: value))
            entity.model?.materials = [material]
        }
    }
}

/// Everything the scene needs to draw the immersive environment this frame.
struct EnvironmentState {
    var id: Int?                 // nil = no environment (shader id = `ImmersiveEnvironment.rawValue`)
    var immersion: Float         // 0…1
    var ambient: SIMD3<Float>    // linear centre colour of the watched window (IMAX light spill)
    /// IMAX ambilight: left / centre / right edge colours, each packed into one float (24-bit RGB).
    var packedAmbilight: SIMD3<Float>
    /// World yaw: the sphere's −Z (the world's front) faces where the viewer looked when it appeared.
    var heading: simd_quatf
    var viewer: SIMD3<Float>
    var floorY: Float
    var rippleCenter: SIMD2<Float>
    var rippleAge: Float
    var waterFloor: Bool
    /// World key light (linear colour, lux, travel direction in world space).
    var lightColor: SIMD3<Float>
    var lightLux: Float
    var lightDirection: SIMD3<Float>

    static let none = EnvironmentState(id: nil, immersion: 0, ambient: .zero, packedAmbilight: .zero,
                                       heading: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), viewer: .zero, floorY: -1.4,
                                       rippleCenter: .zero, rippleAge: 99, waterFloor: false,
                                       lightColor: SIMD3<Float>(1, 1, 1), lightLux: 0,
                                       lightDirection: SIMD3<Float>(0, -1, 0))
}

struct ReticleState {
    var point: SIMD3<Float>?
    var normal: SIMD3<Float>
    var viewer: SIMD3<Float>
    var pinch: Float
    var dwell: Float = 0
    var sizeScale: Float = 1
    var handCursor = false
}

/// All visuals of one RealityKit scene root: windows, floating panels, immersive environment and the
/// reticle. The phone's ARView owns one; the glasses / VR renderer owns one per eye.
@MainActor
final class SpatialSceneBinding {
    let root = Entity()
    let isPrimary: Bool
    private let sortGroup = ModelSortGroup(depthPass: nil)
    private var visuals: [UUID: WindowVisual] = [:]
    private var panelVisuals: [String: PanelVisual] = [:]
    private let reticle: ReticleEntity
    /// VR headset: the air-hand cursor ring, drawn in addition to the head-gaze reticle (both are world-space
    /// entities, so each eye renders them at exactly the same 3D point).
    private let handReticle: ReticleEntity
    private let environment: EnvironmentVisual
    private let dimmer: CinemaDimmer

    init(isPrimary: Bool) {
        self.isPrimary = isPrimary
        reticle = ReticleEntity(sortGroup: sortGroup)
        handReticle = ReticleEntity(sortGroup: sortGroup)
        environment = EnvironmentVisual(sortGroup: sortGroup)
        dimmer = CinemaDimmer(sortGroup: sortGroup)
        root.name = isPrimary ? "spatial-root-primary" : "spatial-root-external"
        root.addChild(environment.sphere)
        root.addChild(environment.ground)
        root.addChild(environment.particles)
        root.addChild(environment.light)
        root.addChild(dimmer.entity)
        root.addChild(reticle.entity)
        root.addChild(handReticle.entity)
    }

    func sync(windows: [SpatialWindow], lighting: RoomLighting, reticle state: ReticleState,
              handCursor: ReticleState? = nil,
              panels: [SpatialPanel] = [], environment envState: EnvironmentState = .none, cinemaDim: Float = 0) {
        environment.sync(envState)
        dimmer.update(dim: cinemaDim, viewer: state.viewer)

        let liveIDs = Set(windows.map(\.id))
        for (id, visual) in visuals where !liveIDs.contains(id) {
            visual.root.removeFromParent()
            visuals.removeValue(forKey: id)
        }
        for window in windows {
            let visual: WindowVisual
            if let existing = visuals[window.id] {
                visual = existing
            } else if let created = try? WindowVisual(window: window, castsShadow: isPrimary, sortGroup: sortGroup) {
                visuals[window.id] = created
                root.addChild(created.root)
                visual = created
            } else {
                continue
            }
            visual.sync(window: window, lighting: lighting)
        }

        let livePanels = Set(panels.map(\.id))
        for (id, visual) in panelVisuals where !livePanels.contains(id) {
            visual.root.removeFromParent()
            panelVisuals.removeValue(forKey: id)
        }
        for panel in panels {
            let visual: PanelVisual
            if let existing = panelVisuals[panel.id] {
                visual = existing
            } else if let created = try? PanelVisual(panel: panel, sortGroup: sortGroup) {
                panelVisuals[panel.id] = created
                root.addChild(created.root)
                visual = created
            } else {
                continue
            }
            visual.sync(panel: panel)
        }

        reticle.update(point: state.point, normalTowardViewer: state.normal, viewer: state.viewer,
                       pinch: state.pinch, dwell: state.dwell, sizeScale: state.sizeScale, handCursor: state.handCursor)
        if let hand = handCursor {
            handReticle.update(point: hand.point, normalTowardViewer: hand.normal, viewer: hand.viewer,
                               pinch: hand.pinch, dwell: 0, sizeScale: hand.sizeScale, handCursor: true)
        } else {
            handReticle.update(point: nil, normalTowardViewer: state.normal, viewer: state.viewer,
                               pinch: 0, dwell: 0, sizeScale: 1, handCursor: true)
        }
    }
}
