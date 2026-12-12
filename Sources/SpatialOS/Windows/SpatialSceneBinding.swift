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

    func update(point: SIMD3<Float>?, normalTowardViewer: SIMD3<Float>, viewer: SIMD3<Float>,
                pinch: Float, dwell: Float, sizeScale: Float) {
        guard let point else {
            entity.isEnabled = false
            return
        }
        entity.isEnabled = true
        let distance = max(simd_length(viewer - point), 0.3)
        let position = point + normalTowardViewer * 0.006
        entity.position = position
        entity.scale = SIMD3<Float>(repeating: distance * 0.55 * sizeScale)
        entity.look(at: viewer, from: position, relativeTo: nil)
        if var m = material, abs(pinch - lastPinch) > 0.01 || abs(dwell - lastDwell) > 0.004 {
            lastPinch = pinch
            lastDwell = dwell
            m.custom.value = SIMD4<Float>(pinch, dwell, 0, 0)
            material = m
            entity.model?.materials = [m]
        }
    }
}

/// Everything the scene needs to draw the immersive environment this frame.
struct EnvironmentState {
    var id: Int?                 // nil = no environment
    var immersion: Float         // 0…1
    var ambient: SIMD3<Float>    // average colour of the active window (IMAX light spill)
    var viewer: SIMD3<Float>
    var floorY: Float
    var rippleCenter: SIMD2<Float>
    var rippleAge: Float

    static let none = EnvironmentState(id: nil, immersion: 0, ambient: .zero, viewer: .zero, floorY: -1.4,
                                       rippleCenter: .zero, rippleAge: 99)
}

struct ReticleState {
    var point: SIMD3<Float>?
    var normal: SIMD3<Float>
    var viewer: SIMD3<Float>
    var pinch: Float
    var dwell: Float = 0
    var sizeScale: Float = 1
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
    private let environment: EnvironmentVisual

    init(isPrimary: Bool) {
        self.isPrimary = isPrimary
        reticle = ReticleEntity(sortGroup: sortGroup)
        environment = EnvironmentVisual(sortGroup: sortGroup)
        root.name = isPrimary ? "spatial-root-primary" : "spatial-root-external"
        root.addChild(environment.sphere)
        root.addChild(environment.ground)
        root.addChild(environment.particles)
        root.addChild(reticle.entity)
    }

    func sync(windows: [SpatialWindow], lighting: RoomLighting, reticle state: ReticleState,
              panels: [SpatialPanel] = [], environment envState: EnvironmentState = .none) {
        environment.sync(envState)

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
                       pinch: state.pinch, dwell: state.dwell, sizeScale: state.sizeScale)
    }
}
